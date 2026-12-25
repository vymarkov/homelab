# ADR-046: `atlas` — native Go bootstrap for the homelab cluster

- Status: Accepted (2026-12-09, owner)
- Date: 2026-12-08
- Deciders: owner
- Related:
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (two-command bootstrap: platform in Terraform, apps via Argo CD)
  - [ADR-023](ADR-023-mailpit-k3d.md) (k3d-only Mailpit; not reproduced by `atlas`, see Decision §10)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (prefer Git over runtime mutators)
  - [ADR-038](ADR-038-t3-relay-k3d.md), [ADR-039](ADR-039-t3-relay-main-module.md) (T3 relay on k3d)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer overlays)
  - ADR-045 (OpenTofu migration; draft PR #162, not merged, so no link yet; this ADR does not depend on it)

## Context

Today the homelab cluster bootstrap is a sequence of shell commands orchestrated by `just` recipes. The entry point is `just provision` (imported from `examples/justfile.common`), which delegates to the example-specific justfile (`examples/complete/justfile`). The full flow is:

1. Validate the secrets source (`.sops.yaml` + `examples/complete/secrets.enc.yaml` for the age path, or `OP_SERVICE_ACCOUNT_TOKEN` / `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN` for the 1Password path).
2. Check that a k3d cluster exists (the `kubeconfig` file at repo root).
3. Run Terraform through its staged bootstrap: initial apply with platform-only flags, then the root Application, then a full apply after Pocket ID is Healthy.
4. On destroy: pause the Argo CD controller, delete the Pocket ID operator CRs, `terraform destroy`, then `just k3d-down`.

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

This is the behaviour `atlas` must reproduce, except the deviations listed in Decision §10.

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
| 7 | If `module.k8s.helm_release.argocd[0]` is NOT in state → apply with `argocd_root_app_enabled=false`, `coder_enabled=false`. |
| 8 | If `module.k8s.kubernetes_manifest.argocd_root[0]` is NOT in state → apply with `argocd_root_app_enabled=true`, `coder_enabled=false`. |
| 9 | Final full `apply`. Pocket ID OIDC clients and groups are Argo-managed CRs (ADR-037), so Terraform needs no Pocket ID wait here. |

### `just k3d-down` and `just destroy`

| Recipe | What happens |
| --- | --- |
| `k3d-down` | `k3d cluster delete <cluster>` (soft-skip) then `rm -f <kubeconfig>`. |
| `destroy` | Require the secrets file; export the kubeconfig; `terraform init`; pause the Argo CD controller and delete the Pocket ID operator CRs (client, group, instance) while Pocket ID is up (ADR-037); `terraform apply -destroy -auto-approve -refresh=false`; `k3d-down`. |

### DR provisioning (`examples/disaster-recovery/justfile`)

DR uses isolated clusters and `terraform apply -target=module.k8s_<role>` in stages. It is a separate flow and a separate ADR; this ADR only ensures the design does not block it.

## Requirements

### Functional

1. **One bootstrap entry point.** `atlas up` reproduces the `just k3d-up` + `just provision` sequence: resolve a target, create a local k3d cluster when asked, generate a Terraform root, and run the staged bootstrap in the same order with the same `-var` flags and equivalent wait conditions. Deliberate deviations from `just` are listed in Decision §10; anything not listed there is a parity bug.
2. **Parity, no runtime dependency on `examples/`.** The CLI must not read `examples/complete` (or any other example) at runtime. `examples/` is a behavioural reference and test fixture only; the CLI reproduces the module wiring and the root-level `coredns_custom` resource itself, from `atlas.yaml` + the `terraform/` module. The k3d-only Mailpit resources (`examples/complete/mailpit.tf`, ADR-023) are not reproduced (owner decision, 2026-12-09).
3. **Existing clusters.** The operator can point `atlas` at an existing cluster with `--kubeconfig`, `--context`, or an existing `KUBECONFIG`, and supply their own config with `--config`.
4. **Local k3d is explicit.** Creating or deleting a k3d cluster happens only with `--local`. A bare `atlas up` never creates a cluster.
5. **Secrets.** Support age-encrypted YAML (`sops`) and both 1Password paths: a service-account token through the Go SDK, or a Connect server (`OP_CONNECT_HOST` + `OP_CONNECT_TOKEN`) through its REST API. The CLI reads them in-process and passes values to Terraform as sensitive inputs; it never shells out to `sops` or `op`. When the age file is missing, offer `atlas secrets-init`; non-interactive runs exit with the hint.
6. **Lifecycle commands.** `provision`, `plan`, `status`, `down`, and `secrets-init` cover the current operational needs. `down` destroys Terraform-managed resources and deletes the k3d cluster only in `--local` mode.
7. **Tool management.** `atlas tools ensure|list|path|prune` manages the only external binaries: `k3d` and `terraform`. Everything else is compiled in.
8. **State backend.** State is local per target by default; the `pg` backend (OpenTofu Postgres) is supported from v1 with required state encryption (Decision §11).

DR subcommands (`atlas dr ...`) are out of scope for this ADR; a separate ADR will cover them.

### Non-functional

8. **Native implementation.** Prefer Go libraries and APIs over shelling out. Shell-out is allowed only where embedding is impossible or unsafe; in v1 that is exactly two tools: k3d and OpenTofu.
9. **No prod cluster creation.** `atlas` never creates Hetzner/prod clusters. Provisioning an existing cluster is allowed; creating a cluster is local-only.
10. **Docs-only in this PR.** This ADR only; no CLI code in this PR.
11. **Backward compatibility.** `just` recipes keep working unchanged until the Phase 4 cutover; after that, operators use `atlas` for the new targets (see Rollback for the state caveat).
12. **Toolchain.** The CLI must build and run inside `devbox shell`. `devbox.json` pins Go 1.24 today, which is too old: `k8s.io/client-go` and `k8s.io/apimachinery` v0.37.4 declare `go 1.26.0` (Findings). Phase 1 sets `cli/atlas/go.mod` to at least 1.26 and raises the `devbox.json` Go pin in the same PR.

### Constraints

- The CLI must never delete or recreate a remote cluster; only `--local` owns the k3d lifecycle.
- The CLI must not modify `devbox.json`, `justfile`, or Terraform module code at runtime. Migration edits those files in Phase 4 as ordinary commits.
- Generated files, and the state when the backend is `local`, live under `.atlas/`, which is gitignored; the CLI never reads or writes `examples/`.
- No secrets in argv or logs; decrypted values are passed through the process environment (`TF_VAR_*`) and never written to `main.tf.json`.
- Terraform state still contains sensitive values by design; `.atlas/` is mode `0700` and documented as secret material.
- Host prerequisites: Docker for `--local`, and Tailscale on the host with MagicDNS. The `pocketid` and `coderd` providers and the Pocket ID MagicDNS wait call tailnet URLs, exactly as in the `just` flow.

## Options

### 1. Shell out to existing CLIs

Use `os/exec` for `k3d`, `terraform`, `kubectl`, `argocd`, `sops`, `op`, and `curl`.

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
| HTTP wait (Pocket ID MagicDNS) | `net/http` | **Embed** (standard library) |
| SOPS decryption | `github.com/getsops/sops/v3/decrypt` | **Embed** |
| age keys | `filippo.io/age` | **Embed** |
| 1Password | `github.com/1password/onepassword-sdk-go` for service accounts; Connect REST for `OP_CONNECT_*` | **Embed** |
| Argo CD readiness/health | client-go: `argocd-server` Deployment status and the `applications.argoproj.io` CR (dynamic client) | **Embed** (no Argo CD SDK, no login) |
| Docker driver/network/MTU | `github.com/moby/moby/client` | **Embed** (daemon remains external) |
| Kubernetes cluster creation | k3d SDK `k3d-io/k3d/v5/pkg/client` | **Not embedded** — v5.9.0 build conflict (moby/moby vs docker/docker client types) with the helm/client-go tree; managed CLI instead |
| Terraform engine | OpenTofu internals | **Cannot embed** — `internal/` packages, no stable API |

The Argo CD Go SDK (`argoproj/argo-cd/v3/pkg/apiclient`) is not used: it pulls `k8s.io/kubernetes` and 15+ `k8s.io/*` modules at `v0.0.0` (see Live verification). The Argo CD REST API is not needed either: `just` already reads Application health from the CR (`kubectl get application ... .status.health.status`), and the CLI login only fed `argocd app get/wait`, which read the same status.

### 3. Hybrid (chosen)

Native Go for everything that can be embedded; managed binaries for k3d and terraform only, downloaded on first use and driven through a narrow interface (`os/exec` + `terraform-exec`). This is the only option that satisfies both "native implementation" and "one installable artifact" without forking a container runtime or an IaC engine.

### 4. CLI framework

| Framework | Pros | Cons |
| --- | --- | --- |
| **Cobra** (chosen) | Standard subcommands, persistent flags, generated help/completion | Larger dependency tree |
| Kong | Declarative, small | Smaller ecosystem |
| urfave/cli v3 | Clean API, fast startup | Fewer plugins |

### 5. Naming

**Chosen: `atlas`.** Distinctive, short, no conflict with the repo name. The code lives in `cli/atlas/`, a separate Go module with its own `go.mod` (`github.com/<owner>/homelab/cli/atlas`, under the repository path of the fork that builds it); the entry point is `cli/atlas/cmd/atlas`. The repo root gets no `go.mod`, the same layout as the existing `scripts/homepage-appset-render/` module (Decision #17).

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
- `terraform-exec` + `terraform`: not tested (no terraform install on the host). The typed-error assessment (`*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`; non-zero exits are `*exec.ExitError`) comes from the library source.
- Argo CD: not installed; an install would take more than 10 minutes on k3d. Bootstrap reads only the `argocd-server` Deployment and the `platform-pocket-id` Application CR through client-go, the same fields `just` reads with kubectl; Phase 1 verifies the waits on a real bootstrap.
- 1Password SDK and Connect REST: not exercised; Phase 1 adds mocked unit tests and one manual run.

## Decision

### 1. Name and shape

The binary is `atlas` (`cli/atlas/cmd/atlas`), built with Cobra. Commands: `up`, `provision`, `plan`, `status`, `down`, `secrets-init`, `tools`.

### 2. Native Go, with two managed binaries

Everything in the bootstrap path is Go:

| Old dependency | Replacement |
| --- | --- |
| `kubectl` | `client-go` (typed `apierrors`) |
| `curl` | `net/http` |
| `sops` CLI | `getsops/sops/v3/decrypt` |
| `op` CLI | `1password-sdk-go` for service accounts; Connect REST for `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN` |
| `argocd` CLI | client-go: `argocd-server` Deployment status and the Application CR (no login) |
| Docker CLI (`docker info`, `docker network`) | `github.com/moby/moby/client` for driver detection, network inspect/create, and MTU |
| `helm` | not needed — the Terraform helm provider runs inside the engine |
| `jq`, `yq`, `gh` | not needed for bootstrap → not in v1 |

Managed binaries (downloaded, checksum-verified, cached, pinned):

- `k3d` — the v5.9.0 SDK did not build alongside helm/client-go (moby/moby vs docker/docker client types), and the owner prefers a downloaded CLI where embedding is not practical. The CLI is the supported path. Phase 1 may re-check the SDK without helm in the tree; the decision stands unless that is clearly cheaper and keeps the binary small.
- `terraform` — the module targets the binary the repo pins (`mise.toml`: terraform 1.15.0 on this line); drive the binary, not internals.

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

**One kubeconfig for every consumer.** The module's providers do not agree on where they look: `helm` and `kubernetes` read `KUBE_CONFIG_PATH`, while the `argocd` provider port-forwards through `KUBECONFIG` and its *current context* (`terraform/providers.tf`). Passing `--context` through to `terraform` would therefore leave the `argocd` provider on whatever context is current. `atlas` resolves the target with client-go loading rules (a `KUBECONFIG` list is merged as kubectl does), then writes a flattened kubeconfig that contains only the selected context, with that context current, to `.atlas/clusters/<id>/kubeconfig` (mode `0600`). Every `terraform` call and every client-go call uses that file: the child gets `KUBECONFIG` and `KUBE_CONFIG_PATH` set to it, and `TF_CLI_ARGS`, `TF_CLI_ARGS_*`, `KUBE_CTX*` and every inherited `TF_VAR_*` removed; `atlas` then sets only its own `TF_VAR_*` for secret-store inputs. Otherwise a `TF_VAR_coder_enabled` left in the shell would override the config during the full apply, where no `-var` is passed for the toggles. For `--local`, the k3d kubeconfig is written there directly; `~/.kube/config` is never touched.

Config precedence: **flags → environment → config file → built-in defaults**. Environment means `ATLAS_<FLAG>` variables plus the standard `KUBECONFIG`, `SOPS_AGE_KEY*` and `OP_*` variables. The repository `atlas.yaml` is the **prod profile used by default**. `--config <path>` **replaces** it entirely; there is no merge, and missing required keys are an error. Built-in defaults cover only values absent from the file (for example the cache directory and the local cluster name `atlas`).

`env` follows the same order: `--env`, then `ATLAS_ENV`, then `module.env` from the config. For `--local` only, a config may leave `module.env` unset; `atlas` then derives it like `examples/complete/justfile` does: `ENV`, else `DEVPOD_WORKSPACE_ID` when `DEVPOD=true`, else `HOSTNAME`. This keeps MagicDNS names unique per host on a shared tailnet. A non-local target with no `env` is a config error. `just k3d-up` derives the same value, so a derived `env` allows one k3d cluster per host: `atlas up --local` refuses to start next to another k3d cluster unless `env` is chosen with `--env`, `ATLAS_ENV` or `module.env` (two clusters with one `env` claim the same MagicDNS names; the second gets a `-1` suffix and the Pocket ID URL wait never matches).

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
  map:                     # module input -> key in the decoded secrets map
    argocd_github_token: argocd.github_token
    sops_age_private_key: sops_operator.age_private_key
    pocketid_api_token: pocket_id.api_token
    hermes_openrouter_api_key: { key: hermes.openrouter_api_key, default: "" }
    cloudflare_api_token: { key: cloudflare.api_token, default: null }
    tailnet_network_name: { key: tailscale.network_name, sensitive: false }
    # ... every module input whose value comes from the secret store
state:
  backend: local           # local (default) | pg
  # pg:
  #   conn_str_key: state.pg_conn_str   # secret-store key; else ATLAS_PG_CONN_STR
  #   schema: atlas                     # default
  # encryption:                         # required for pg, optional for local
  #   passphrase_key: state.passphrase  # secret-store key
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

The repo root is the nearest ancestor containing `.git` or `atlas.yaml`; `atlas` must run inside the repository, and `.atlas/` plus relative secret paths resolve from there. The `module:` map is passed to `module "k8s"` after validation against a generated schema derived from `terraform/variables.tf` (checked in; a drift test fails when the module gains a variable). Unknown keys are an error, not silently ignored.

**Values are literals only.** `module:` holds YAML literals (scalars, lists, maps); there is no expression or template syntax. Wiring that is an expression today moves into the module in Phase 1 (owner decision, 2026-12-09), so every profile stays literal:

| Today in `examples/complete/main.tf` | After Phase 1 |
| --- | --- |
| `atuin_public_subdomain = "atuin-${var.env}"` | Module defaults the subdomain to `atuin` on prod and `atuin-<env>` elsewhere (`local.ts_suffix`) when the input is empty. |
| `cursor_self_hosted_agents_config.extra_env = merge(secrets.cursor.extra_env, {...})` | New sensitive module input for the secret part of `extra_env`, merged inside the module; the non-secret part stays in the config object. No secret ever lands in `main.tf.json`. |
| `tailscale_dnsconfig_enabled = var.tailscale_dnsconfig_enabled \|\| var.t3_relay_enabled` | Module turns DNSConfig on when `t3_relay_enabled` is true. This also changes prod behaviour when the relay is enabled there. |

`examples/complete/main.tf` switches to the new inputs in the same Phase 1 commit, so the `just` flow keeps working.

**Secret map entries.** `secrets.map` is the only bridge from the decoded secret store to module inputs. An entry is either a key string or an object with `key`, optional `default` (for keys the old flow read with `try(..., "")` or `try(..., null)`), and optional `sensitive` (default `true`). `sensitive: false` exists for values that live in the secret store but are not secret, such as `tailnet_network_name`, which `examples/onepassword` unwraps with `nonsensitive()`; marking it sensitive would taint hostnames and outputs. Key syntax follows the provider: dotted YAML paths for `sops`, flat field labels for 1Password. Values are never in `atlas.yaml`.

The checked-in `atlas.yaml` is the prod profile. The owner confirmed on 2026-12-09 that the platform has not yet been applied to the prod cluster, so its first apply starts from an empty `.atlas` state and nothing needs adoption. A plan from empty state always shows only creates, so it cannot prove the cluster is clean. Before the first apply, `atlas status` against prod must show no platform footprint (no `argocd` namespace, no Helm release secrets for the module's charts); an `already exists` during that apply means the precondition was wrong, and the rollout stops. Phase 1 starts from a `dev.yaml` derived from `examples/complete` and adds the prod profile after that plan has been reviewed.

### 5. Generated Terraform root

`atlas` does not use an example directory. For each target it owns a root under `.atlas/clusters/<id>/`:

| Target | Directory (`<id>`) |
| --- | --- |
| `--local` with name `atlas` | `.atlas/clusters/local-atlas/` |
| existing kubeconfig/context | `.atlas/clusters/ctx-<context>-<sha256(server URL)[:8]>/` |

The ID never depends on the kubeconfig file path: a path hash would map one state to whatever context the file happens to select. Each target directory records the API server URL and CA fingerprint in `target.json` on first use; a later run whose resolved cluster does not match refuses to plan or apply. The authoritative copy of that record lives in the state itself (`terraform_data.atlas_target`, Decision §11), so the check also works on a machine that has never run the target before.

The directory holds the generated `main.tf.json`, the flattened `kubeconfig`, `target.json`, the lock, `.terraform/`, `.terraform.lock.hcl`, and, with the `local` backend, the state (Decision §11). `.atlas/` is gitignored and created with mode `0700`; state contains secrets and is treated as secret material. Only `main.tf.json` and `kubeconfig` are rewritten on every run (do not hand-edit them); state, lock file and `target.json` are kept. The provider lock file is not committed, the same as `examples/complete` today.

What the generated root contains:

- The `terraform.backend` block (`local` with a path, or `pg` with only `schema_name`) and `terraform_data "atlas_target"` recording the API server URL and CA fingerprint (Decision §11).
- `terraform.required_version` and a `kubernetes` provider block (needed for the root-level ConfigMap). The module declares and configures its own providers.
- `module "k8s" { source = "../../../terraform" }` with the `module:` map from `atlas.yaml` as inputs; the staged toggles and every secret input are passed as `var.<name>`, the rest are literals.
- A root-level `kubernetes_config_map_v1.coredns_custom`, equivalent to the resource in `examples/complete/main.tf` (reference only): emitted when `coredns.enabled` is true, with `count` computed by the renderer as `1` when `tailscale_dnsconfig_enabled` or `t3_relay_enabled` is true (otherwise `0`), namespace `kube-system`, and `ts.server` forwarding `ts.net` to `coredns.nameserver_ip`. The k3d profile sets `enabled: true` and `10.43.0.20`; the prod profile leaves it off unless the cluster needs it.
- `variable` blocks for `env` and the staged toggles (`argocd_root_app_enabled`, `coder_enabled`) with defaults from config, so the orchestrator's `-var` overrides apply. Pocket ID OIDC is always on (ADR-037), so there is no `pocketid_oidc_enabled` toggle on this line. Every input that comes from the secret store is also a root variable, marked `"sensitive": true` unless its map entry says `sensitive: false`; the CLI passes its value through `TF_VAR_<name>` in the child process environment, so no secret is written to `main.tf.json`. Other module inputs are literals in the `module` block.
- `output` blocks re-exporting the module's `argocd_url`, `pocket_id_app_url` and `homepage_url` (as `nonsensitive`) and `argocd_admin_password` (sensitive), matching `examples/complete/outputs.tf`. `atlas up` prints the URLs at the end; `atlas` never reads the password output.
- No `data "sops_file"` and no `sops` provider. Secret decoding happens in Go before Terraform starts.
- No Mailpit resources (owner decision, 2026-12-09; see §10).

### 6. Secrets

| Provider | How `atlas` reads it |
| --- | --- |
| `sops` (default) | `decrypt.File` with the standard sops age key lookup (`SOPS_AGE_KEY`, `SOPS_AGE_KEY_FILE`, then `~/.config/sops/age/keys.txt`), then YAML decode. |
| `onepassword-sdk` | `onepassword-sdk-go`: vault by name, item by title, flatten section fields into the decoded key map. Authenticates with `OP_SERVICE_ACCOUNT_TOKEN`. |
| `onepassword-connect` | Connect REST with `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN`: `GET /v1/vaults`, `GET /v1/vaults/{id}/items`, same field flattening. |

The decoded map is the single source for module inputs that come from the secret store, wired through `secrets.map`. A key that the map references but the store lacks, with no `default`, fails before any Terraform command runs.

Missing age file: interactive runs offer `atlas secrets-init`; non-interactive runs exit with the hint. `atlas secrets-init` is a **new** command for the Terraform secrets file only:

1. Reuse the age identity from the standard sops key lookup, or generate one at `~/.config/sops/age/keys.txt` (never overwritten).
2. Prompt, with hidden input, for every key in the active config's `secrets.map`; keys with a `default` may be left empty.
3. Encrypt with the age recipient and write the configured `secrets.file`; never overwrite without `--force`.

It does **not** replace `scripts/secrets-init.sh`, which renders the in-cluster `argocd/**/*.yaml.example` SopsSecret templates into `argocd/**/*.enc.yaml` (ADR-034). That script stays as is and is out of scope. Phase 1 adds a `.sops.yaml` rule for the root `secrets.enc.yaml` (the current rules only cover `examples/complete/`, `argocd/` and `.env`).

### 7. No migration, no adoption

`.atlas` starts empty and provisions a new cluster/resources from scratch. `examples/complete` and its state are left alone. This is deliberate: the default local cluster is new (`atlas`), so there is nothing to migrate.

Adopting a cluster whose resources were created by another state is **not** supported in v1: Terraform will report `already exists`. A future `atlas adopt` (state import) is out of scope. This limitation is shown in `atlas up --help`.

### 8. Bootstrap order (parity with `just provision`)

`atlas up` and `atlas provision` share the same orchestrator. `up --local` may create the cluster; `provision` requires a resolvable target and never creates one.

1. **Preflight.** Load and validate config, decode secrets, resolve the target, check `target.json`, take `.atlas/clusters/<id>/.apply.lock`. In `--local` mode, check the Docker daemon and the k3d binary.
2. **Cluster (local only).** If `k3d cluster get <name>` fails, create it exactly like `just k3d-up`: detect the Docker driver, add `--snapshotter=native` on vfs, always `--disable=servicelb`, create the `k3d-<name>` bridge with the host MTU when missing (Docker client for the network; default-route NIC and MTU read from `/proc/net/route` and `net.InterfaceByName`, replacing `ip` and `/sys`), then `k3d cluster create <name> --kubeconfig-update-default=false --kubeconfig-switch-context=false [--network k3d-<name>] --wait`. Write the kubeconfig to `.atlas/clusters/local-<name>/kubeconfig` with mode `0600`. If the cluster exists, reuse it. **If `atlas` is about to create the cluster but the target state is not empty**, it stops: that state describes a cluster that no longer exists, and its gates would skip stages. The hint is `atlas down --local` (which archives the orphaned state) and then `up` again.
3. **Render and init.** Write `main.tf.json` and the flattened `kubeconfig`; run `terraform init -input=false` with the child environment from §3.
4. **State gates.** `terraform state list` (without `-var`); a staged apply runs only when its gate address is missing from state.
5. If `module.k8s.helm_release.argocd[0]` is absent → `terraform apply -auto-approve -var 'argocd_root_app_enabled=false' -var 'coder_enabled=false'`.
6. If `module.k8s.kubernetes_manifest.argocd_root[0]` is absent → `terraform apply -auto-approve -var 'argocd_root_app_enabled=true' -var 'coder_enabled=false'`.
7. **Pocket ID already Healthy?** Read `.status.health.status` of Application `platform-pocket-id` in namespace `argocd` via the client-go dynamic client (the field `just` reads with kubectl). If `Healthy` → MagicDNS wait → full apply, done.
8. **Argo CD server wait.** Poll the `argocd-server` Deployment in `argocd` until `Available` (60 × 10 s), re-checking step 7 each loop; on Healthy, skip to the MagicDNS wait. This replaces the `just` probe of `<argocd_url>/healthz` through the Tailscale ingress (see §10).
9. **Application wait.** Poll until the `platform-pocket-id` Application exists (60 × 10 s), then until its health is `Healthy` (900 s total). No Argo CD login and no admin password are needed.
10. **MagicDNS.** Read ConfigMap `pocket-id-public` (namespace `pocket-id`) key `APP_URL` via client-go; poll the URL (60 × 5 s, 10 s per request, accept 200/302/204, TLS verification skipped as `curl -k` did). If the ConfigMap key is missing, fail with the Layer-3 hint. This is the first step that needs the host on the tailnet.
11. **Full apply.** `terraform apply -auto-approve` against the same root.

The `just` flow no longer waits before its final apply (ADR-037 removed the Terraform → Pocket ID dependency), so steps 7-10 are `atlas`'s own readiness gates: they delay the same final apply until the platform is observable, they never change what is applied.

The `-var` flags, including `-var env=<value>`, are passed on the command line of every `plan`/`apply` (not exported through `TF_CLI_ARGS`); `state list` and `output` never receive `-var`. The wait budgets above are the defaults; `--timeout` replaces the total budget of each wait.

### 9. Other commands

| Command | Behaviour |
| --- | --- |
| `plan` | Resolve target, render root, `terraform init`, `terraform plan`. Never creates a cluster. |
| `status` | Read-only: nodes, platform footprint (namespaces, Helm release secrets), Argo CD `Application` CRs via client-go (no login), local state presence, and the URLs from the root outputs. Never creates a cluster. |
| `down` | Mirror the `just destroy` flow (ADR-037): pause the Argo CD controller, delete the Pocket ID operator CRs (client, group, instance), then `terraform apply -destroy -auto-approve -refresh=false`. Deletes the k3d cluster **only** when the target is local; an existing cluster is never deleted. If a local cluster is already gone, skips the Terraform steps, moves the orphaned state to `.atlas/clusters/local-<name>.orphaned-<timestamp>/`, removes the kubeconfig, and warns that tailnet devices created by the Tailscale operator may need manual removal. Confirmation: `--local` needs an interactive "yes" or `--yes`; a non-local target destroys the whole platform on a live cluster, so it needs `--confirm <id>` with the exact target ID, and `--yes` alone is refused. |
| `secrets-init` | Create the Terraform secrets file described in §6 (age identity if absent, hidden prompts for `secrets.map` keys, encrypted `secrets.file`); never overwrite without `--force`. Does not touch `argocd/**/*.enc.yaml`. |
| `tools ensure/list/path/prune` | Manage only `k3d` and `terraform` in `~/.cache/atlas/bin/<tool>-<version>` (override with `--tools-cache` or `ATLAS_TOOLS_DIR`). |

### 10. Deliberate deviations from `just`

Parity is the default. These are the only intended differences; each is an owner decision or a fix for a hazard the recipes do not have:

| `just` today | `atlas` | Why |
| --- | --- | --- |
| `examples/complete/mailpit.tf`: Mailpit, `pocket-id-smtp`, `vaultwarden-smtp`, NetworkPolicy (ADR-023) | Not created | Owner decision, 2026-12-09. The Pocket ID and Vaultwarden SMTP `envFrom` is optional, so both apps run without it, but Pocket ID email login codes (and `just mailpit-otp`) are not available on `atlas` clusters. |
| `<argocd_url>/healthz` over the Tailscale ingress, `argocd login`, `argocd app get/wait` | `argocd-server` Deployment `Available` and Application CR health via client-go | Owner decision, 2026-12-09. Same health field, no login. The ingress is no longer checked at this point; the Pocket ID MagicDNS wait still blocks the final apply until Layer 3 answers. |
| Expressions in the root (`atuin-${var.env}`, `merge()` of a secret map, DNSConfig `\|\|` relay) | Derived inside the module (Phase 1) | Owner decision, 2026-12-09: config stays literal, secrets stay out of `main.tf.json`. |
| `TF_VAR_*`, local `*.tfvars` and the example's `variable` defaults override any input | Only config, `--env`/`ATLAS_ENV`, and the staged toggles; inherited `TF_VAR_*` are removed | The generated root declares only `env`, the staged toggles and secret-store inputs as variables; any other change goes through `--config`. |
| State in `examples/complete/terraform.tfstate`, no backend, no encryption | `local` per target by default, or `pg` with required encryption; inherited `PG_*` and `TF_ENCRYPTION` removed | Owner decision, 2026-12-09 (Decision §11). |
| `TF_CLI_ARGS` carries `-var=env` | Explicit `-var`; inherited `TF_CLI_ARGS*` removed | Ambient flags must not leak into `state list` or into applies. |
| Repo-root `kubeconfig`, `KUBECONFIG`/`KUBE_CONFIG_PATH` exported to the shell | Flattened per-target kubeconfig under `.atlas/`; every other inherited `KUBE_*` (`KUBE_CTX*`, `KUBE_HOST`, `KUBE_TOKEN`, `KUBE_CLIENT_*`, `KUBE_CLUSTER_CA_CERT_DATA`, `KUBE_INSECURE`, …) is removed from the child env | `--context` must reach every provider, including the `argocd` port-forward (§3). The `helm` and `kubernetes` providers read `KUBE_HOST`, `KUBE_TOKEN` and similar variables as overrides, so a value left in the operator's shell could point an apply at another cluster. |

### 11. State backend: local by default, Postgres optional

Owner decision, 2026-12-09: backend support is part of v1, not a later ADR. Two backends: `local` (default) and `pg` (OpenTofu's Postgres backend). Others (S3, GCS, HTTP, Kubernetes) are out of scope.

| | `local` (default) | `pg` |
| --- | --- | --- |
| Where state lives | `.atlas/clusters/<id>/terraform.tfstate` | One row per target in the `states` table of schema `state.pg.schema` (default `atlas`) |
| Target separation | One directory per target | One workspace per target ID in the same schema; `default` is unused. The module never reads `terraform.workspace`, so the name changes nothing in resources |
| Rendered into `main.tf.json` | `terraform.backend.local.path` | `terraform.backend.pg.schema_name` only; the connection string is never written to disk |
| Connection | - | `PG_CONN_STR` in the child env, from the secret-store key `state.pg.conn_str_key`, or `ATLAS_PG_CONN_STR` when the key is unset |
| Lock held by `terraform` per command | Local file lock | `pg_try_advisory_lock` on the workspace row (plus a creation lock for a new workspace) |
| Lock held by `atlas` for the whole run | `.atlas/clusters/<id>/.apply.lock` | Session advisory lock on its own Postgres connection (`pgx`), two-key form `(atlas class, hash(<id>))`; the two-key and one-key spaces do not overlap, so it cannot collide with terraform's lock |
| State encryption | Optional, off by default (parity) | **Required**: `atlas` refuses a `pg` target without `state.encryption` |

**Why `atlas` holds its own lock.** One `up` runs several `terraform` commands (`state list`, up to three staged applies, a full apply). Terraform's lock covers one command, so two operators on two machines could interleave stages. The session lock spans the whole run and dies with the connection, so a crashed run does not leave it stuck.

**Encryption.** `atlas` builds an OpenTofu-style state encryption config (PBKDF2 key provider, AES-GCM method, applied to `state` and `plan`) with the passphrase from the secret-store key `state.encryption.passphrase_key`, and passes it to `terraform` through `TF_ENCRYPTION`. Nothing about it is written to `main.tf.json`. Losing the passphrase makes the state unreadable; it lives in the same secret store as the other inputs and is backed up with it.

**Where Postgres runs.** Outside any cluster whose state it holds; otherwise `down` and DR depend on the cluster they destroy. `atlas` warns when `sslmode=disable` is used with a non-loopback host.

**Target identity across machines.** `target.json` is local, so a second machine with a `pg` backend would not have it. The generated root therefore also contains `terraform_data "atlas_target"` with the API server URL and CA fingerprint as input. Before any `plan` or `apply`, `atlas` reads it with `terraform state pull` and refuses (exit 2) when the resolved cluster differs. This works for both backends; `target.json` becomes a local cache of the same record.

**Orphaned state with `pg`.** `up --local` refuses over a non-empty workspace, as it does over a non-empty local state. `down --local` on a missing cluster writes `terraform state pull` to `.atlas/clusters/<id>/archive/<timestamp>.tfstate` (mode `0600`, decrypted, secret material) and then deletes the workspace.

**Switching backends.** `atlas state migrate --to pg|local` runs `terraform init -migrate-state -force-copy` between the two configs under both locks, enables the `unencrypted` fallback for that run only when the source state is plain, and checks that lineage and serial match afterwards. The prod profile has never been applied (Decision #16), so it can start on `pg` directly.

**Environment.** Inherited `PG_*` and `TF_ENCRYPTION` are removed from the child env; `atlas` sets only what it resolved, so a stray `PG_SCHEMA_NAME` cannot point a run at another schema.

## CLI UX

```bash
# Local dev cluster: create/use k3d "atlas" with a dev wiring file
atlas up --local --config dev.yaml

# Existing cluster: repo atlas.yaml (prod profile) is used by default
atlas up --kubeconfig ~/.kube/homelab-prod
atlas up --context homelab-prod
atlas provision --kubeconfig ~/.kube/staging --config staging.yaml   # another cluster, its own full config

# No target is an error with a hint; nothing is created
atlas up

# Read-only and lifecycle
atlas plan --context homelab-prod
atlas status --local
atlas down --local --yes
atlas down --context homelab-prod --confirm ctx-homelab-prod-1a2b3c4d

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
| `--env` | Override `module.env` (also `ATLAS_ENV`) | config value; for `--local` without one, `ENV` → `DEVPOD_WORKSPACE_ID` → `HOSTNAME` |
| `--yes` | Skip the `down --local` confirmation; not enough for a non-local `down` | `false` |
| `--confirm` | Exact target ID required by `down` on a non-local target | none |
| `--dry-run` | Print the resolved plan and commands without executing | `false` |
| `--verbose` / `--quiet` | Debug output / errors only | `false` |
| `--timeout` | Total budget for each bootstrap wait (duration) | the `just` budgets in Decision §8 |
| `--terraform-bin` | Use this binary (a compatible `terraform` or `tofu`) instead of the managed one | auto-managed |
| `--tools-cache` | Tool cache directory | `~/.cache/atlas/bin` |
| `--log-format` / `--log-file` | `text` (TTY) or `json`; append logs to a file | `text` / none |

There is no `--tf-dir`, `--secrets-file`, or `--offline` flag: the root is generated, secrets come from config, and there is no fat build. `--env` is applied as an explicit `-var env=<value>` on `plan`/`apply` (not via `TF_CLI_ARGS`), and `state list`/`output` never receive it.

### Configuration precedence and errors

Flags override environment, environment overrides the config file, and the config file overrides built-in defaults. `--config` is a full replacement, not a patch. Unknown YAML keys, an unknown `module:` key (not in `terraform/variables.tf`), a missing required key, a `secrets.map` key absent from the store without a `default`, a target that does not match `target.json`, or an invalid target combination fail before any Terraform command runs.

## Architecture

```mermaid
flowchart TD
    subgraph cli [atlas CLI]
        cmd["Commands: up / provision / plan / status / down / secrets-init / tools"]
        cfg["Config: flags, env, atlas.yaml"]
        orch["Orchestrator: staged bootstrap"]
        render["Root renderer: main.tf.json"]
        tools["Tools: k3d + terraform only"]
    end

    subgraph embedded [Compiled in]
        clientgo["client-go"]
        http["net/http"]
        sops["sops/decrypt"]
        age["filippo.io/age"]
        onepassword["1Password SDK + Connect REST"]
        docker["Docker client"]
    end

    subgraph managed [Managed binaries]
        k3d["k3d (CLI)"]
        terraform["terraform (terraform-exec)"]
    end

    subgraph targets [Targets]
        cluster["k3d cluster (local) or existing cluster"]
        state[".atlas/clusters/&lt;target&gt;/ state"]
        secrets["SOPS/1Password source"]
        dockerd["Docker daemon (local only)"]
    end

    cmd --> cfg
    cmd --> orch
    cmd --> tools
    orch --> render
    render --> terraform
    orch --> k3d
    orch --> terraform
    orch --> clientgo
    orch --> docker
    orch --> sops
    orch --> age
    orch --> onepassword
    k3d --> cluster
    terraform --> state
    clientgo --> cluster
    docker --> dockerd
    sops --> secrets
    age --> secrets
    onepassword --> secrets
```

### Package structure (proposed)

```
cli/atlas/               # separate Go module; the repo root has no go.mod
  go.mod                 # module github.com/<owner>/homelab/cli/atlas
  cmd/atlas/             # main entry point
  internal/
    config/              # atlas.yaml schema, flags, precedence, validation
    render/              # atlas.yaml -> .atlas/clusters/<id>/main.tf.json
    bootstrap/           # staged orchestrator (state gates, waits, full apply)
    cluster/
      k3d/               # managed k3d binary: create/get/delete/kubeconfig
      docker/            # Docker client: driver, k3d-<name> network, host MTU
      target/            # target resolution, IDs, target.json, flattened kubeconfig
    terraform/                # terraform-exec wrapper (init/plan/apply/state/output)
    kube/                # client-go: flattened kubeconfig, ConfigMap reads, Deployment waits, nodes
    argocd/              # client-go: argocd-server readiness, Application CR health
    secrets/             # sops, age, 1Password; secrets-init
    state/               # backend rendering, pg session lock (pgx), encryption config, migrate
    tools/               # ensure/list/path/prune for k3d + terraform
    lock/                # per-target advisory lock
    cmd/                 # Cobra commands and wiring
```

The orchestrator depends on narrow interfaces (`Cluster`, `Engine`, `Kube`, `ArgoCD`, `Secrets`) so unit tests can run the exact order without a cluster. `ArgoCD` is a read-only view over the Application CR, not an API client.

## Resume, concurrency, and logging

**Resume is state-driven, not checkpoint-driven.** Every run re-reads `.atlas/clusters/<id>/` state and the Application CR health, then continues from the furthest completed gate. This is the existing `just provision` behaviour; no `--resume` flag and no checkpoint file.

| Failure point | Re-run behaviour |
| --- | --- |
| Config, secrets, target, Docker preflight | Fails before any write; fix and re-run. |
| k3d create interrupted | `k3d cluster get` decides reuse or create; a half-created cluster is reported with `atlas down --local` as the recovery path. |
| Local cluster deleted outside `atlas` | `up --local` refuses to create a new cluster over non-empty state; `down --local` archives the orphaned state. |
| `terraform init` | Idempotent; re-runs. |
| Any staged apply | State records what exists; the next run skips completed gates and re-plans the rest. |
| Argo CD or MagicDNS wait timeout | The cluster stays up; re-run continues at the wait stage. |
| `down` interrupted | Pre-destroy apply and `destroy` are safe to repeat; k3d delete uses `|| true` semantics. |

**Concurrency:**

- **One writer per state.** With the `local` backend the CLI takes an advisory lock at `.atlas/clusters/<id>/.apply.lock`; with `pg` it holds a Postgres session advisory lock for the whole run (Decision §11). Either way it exits with instructions if another process holds the lock. Two runs against the same target must never overlap.
- **Terraform parallelism stays at the default** (`-parallelism=10`); the CLI does not expose it in v1.
- **Read-only fan-out is allowed:** `status` and first-run tool downloads may run concurrently with a bounded `errgroup` (limit 4). Downloads are checksum-verified before use.
- Different targets have different state directories; they can run concurrently except for shared Docker/k3d resources.

**Logging:** `log/slog`. Human-readable text on a TTY; `--log-format=json` for CI. `--verbose` enables debug and echoes command output; `--quiet` shows errors only; `--log-file` appends for post-mortem.

**Redaction:** the logger and `--dry-run` never print values from the secrets map, `SOPS_AGE_KEY`, `SOPS_AGE_KEY_FILE`, `OP_SERVICE_ACCOUNT_TOKEN`, `OP_CONNECT_TOKEN`, the Postgres connection string (`PG_CONN_STR`), the state passphrase or `TF_ENCRYPTION`, or any `TF_VAR_*` derived from secrets. `atlas` never reads sensitive Terraform outputs; the operator reads them with `terraform output` in the target directory. Decrypted values are passed only through the child process environment.

## Phased migration with rollback

### Phase 1: Native `up` / `provision`

- Config schema, renderer, target resolution, local k3d lifecycle, secrets, staged orchestrator, `up`/`provision`; create the `cli/atlas/` module, its CI workflow, and `renovate.json` (the owner installs the Renovate GitHub app); add `.atlas/` to `.gitignore`. Until Phase 3 ships `secrets-init`, a missing secrets file only prints how to create it by hand (`age-keygen`, `sops --encrypt`) and which keys the active `secrets.map` needs.
- Module changes from Decision §4 (atuin subdomain default, sensitive `extra_env` input, DNSConfig with the relay), with `examples/complete` switched to them in the same commit and `just provision` re-run on a fresh k3d cluster.
- Add a `dev.yaml` derived from `examples/complete` (without Mailpit) and the repo-root `atlas.yaml` prod profile. Before the first prod apply, review `atlas plan` and check the no-footprint precondition with `atlas status` (Decision §4).
- State backends from Decision §11: `local` and `pg`, the session lock, `terraform_data.atlas_target`, required encryption for `pg`.
- **Parity target:** the behaviour of `just k3d-up` + `just provision` for `examples/complete`, minus the deviations in Decision §10; the example is the test fixture, not a runtime input.
- **Validation:** run the CLI on a fresh local k3d cluster and compare the staged order and final app health with `just`.
- **Rollback:** `just` remains untouched and works against its own `examples/complete` root and state.

### Phase 2: `down`, `plan`, `status`

- `down` (pre-destroy cleanup → destroy → local k3d delete), `plan`, `status` (shows backend and workspace), `atlas state migrate`.
- **Parity with:** `just destroy`, `terraform plan`, `just k3d-status`.

### Phase 3: `secrets-init`

- `atlas secrets-init` as specified in Decision §6: age identity if absent, prompts for the `secrets.map` keys, encrypted `secrets.file`.
- **Parity with:** none. `just` has no equivalent; `scripts/secrets-init.sh` renders in-cluster SopsSecrets and is unchanged.

### Phase 4: Cutover

- Add `atlas` to `devbox.json`; update `AGENTS.md` and `README.md`. `AGENTS.md` currently says Terraform is applied to k3d "only through `examples/complete/`, never `terraform/` directly"; that rule changes to "through `atlas` (or `examples/complete/` while it exists)".
- Redirect `just provision` / `just k3d-up` / `just destroy` only **after** operators have moved to `atlas` targets and the old `examples/complete` cluster/state is retired (or explicitly abandoned).
- Do **not** redirect the recipes while the old state is still operational: a wrapper cannot import that state, so it would either recreate resources or fail with `already exists`.
- This is the first phase that edits justfiles and devbox config; it is a normal reviewed commit, not a runtime mutation.

### Phase 5: Cleanup

- Remove recipes that only forward to `atlas`; keep `just` only if a compatibility shim is still useful.

### Rollback reality

The CLI and `just` use **different roots and different state**: `.atlas/clusters/<id>/` versus `examples/complete/terraform.tfstate`. That prevents state corruption, but it does **not** make them interchangeable on the same cluster: resources created by the CLI are absent from the `just` state, so `just provision` would try to create them and fail with `already exists`.

Therefore:

- During Phases 1–3 the CLI is opt-in **per cluster**; do not alternate tools against the same cluster.
- To roll back a cluster bootstrapped by `atlas`, run `atlas down` (local: deletes the cluster; existing: destroys Terraform resources), then bootstrap it with `just`, or start from a fresh local cluster.
- The unchanged old flow uses its own default cluster (`homelab-sandbox`), so it remains a safe fallback during migration.

## Test plan

### Unit tests (no cluster)

| Test | Method |
| --- | --- |
| Config precedence | flags → env → file → defaults; `--config` replaces, never merges; unknown keys fail. |
| Renderer | Golden `main.tf.json`: module source, `coredns_custom`, sensitive variable blocks, `sensitive: false` entries as plain variables, outputs, no `sops_file`, no Mailpit, secrets absent from the file. |
| Target resolution | Only `up --local` creates; `provision`/`plan`/`status`/`down --local` require an existing cluster; `--kubeconfig`/`--context`/existing `KUBECONFIG` never create; no target errors; `--cluster` without `--local` errors; `--local` with `--kubeconfig`/`--context` errors. |
| Kubeconfig and target ID | Flattened file has exactly the selected context as current; child env has `KUBECONFIG` = `KUBE_CONFIG_PATH` = that file and no `TF_CLI_ARGS*`, inherited `TF_VAR_*`, or inherited `KUBE_*` besides the two it sets; ID ignores the file path; a server/CA mismatch with `target.json` refuses. |
| `env` default | `--env` → `ATLAS_ENV` → config; `--local` without one derives `ENV` → `DEVPOD_WORKSPACE_ID` → `HOSTNAME`; non-local without one fails. |
| Orphaned local state | Creating a local cluster over non-empty state refuses; `down --local` on a missing cluster archives the state. |
| Stage order | Mocks for Engine/Kube/ArgoCD; assert the exact gate order, `-var` flags, wait budgets, and early exits (Pocket ID already Healthy before and during the server wait). |
| Coredns resource | Emitted only when `coredns.enabled`; uses the configured nameserver IP; absent from the prod profile. |
| Secrets | SOPS/age fixture; 1Password SDK and Connect REST mocked; dotted vs flat keys; `default` and missing-key errors; missing file prompts vs non-interactive hint; values never appear in rendered files or logs. |
| Error mapping | k3d stderr → hints; terraform `*exec.ExitError`; Application not found / not Healthy; Docker unreachable. |
| Signals and lock | SIGINT during a fake `terraform` run: child receives it first; lock released only after the child exits. |
| `down` confirmation | Non-local `down` refuses `--yes` alone and a wrong `--confirm`; accepts the exact ID. |
| No `examples/` dependency | Run unit/integration tests from a copy without `examples/`; bootstrap still renders and initialises. |

### Integration tests (local k3d only)

| Test | Method | Evidence |
| --- | --- | --- |
| Fresh local bootstrap | `atlas up --local --config dev.yaml` on a clean host; verify cluster, nodes, all expected apps Synced/Healthy. | `atlas status --local` output (nodes, Applications) in PR. |
| Existing cluster | `atlas up --kubeconfig <k3d kubeconfig>`; verify no cluster is created and the kubeconfig is untouched. | `k3d cluster list` before/after. |
| No target | `atlas up` with no kubeconfig/context/`--local`; verify the hint and no state directory created. | CLI output. |
| `pg` backend | Throwaway Postgres container plus a local k3d cluster: `up`, a second concurrent `up` refused by the session lock, `state pull` encrypted at rest, `state migrate` local→pg keeps lineage and serial. | Log excerpt and `SELECT name FROM atlas.states`. |
| Re-run / resume | Interrupt after the platform apply; re-run; verify it skips completed gates and finishes. | Log excerpt. |
| `down` local | `atlas down --local --yes`; cluster and generated kubeconfig removed. | `k3d cluster list`. |
| `down` existing | `atlas down --kubeconfig <path> --confirm <id>`; Terraform resources destroyed, cluster still exists. | `k3d cluster list`. |
| `--context` isolation | Kubeconfig with two k3d contexts, current context = A; `atlas up --context B`; only B gets resources, including the Argo CD account token from the `argocd` provider. | `atlas status` for both. |
| Renderer against module | `terraform init` + `terraform validate` from a generated root; `terraform plan` after a successful apply is empty. | Captured plan. |

### Rules

- Integration runs on throwaway local k3d clusters only; no prod, no shared state.
- Parity is checked by running old and new flows on **separate** clusters and comparing the stage sequence and final health, not by sharing a state.

## Distribution and tool management

### One artifact

`atlas` is a single static Go binary (`CGO_ENABLED=0`). It embeds client-go, the Docker client, `net/http`, sops, age, and the 1Password SDK. Users install `atlas`, Docker (for `--local`) and Tailscale; the CLI downloads `k3d` and `terraform` on first use, and `terraform` resolves providers from `registry.terraform.io`. No kubectl, argocd, helm, sops, age, gh, jq, or yq install is required.

There is **no fat/offline build** in v1: embedding k3d and terraform would re-introduce the binaries this decision removes and add 500+ MB. Air-gapped use is supported by pre-seeding the tool cache (`ATLAS_TOOLS_DIR` or `--tools-cache`) plus a provider mirror configured through the standard `TF_CLI_CONFIG_FILE`, not by a second build artifact.

### Managed tools

| Tool | Why it is not embedded | Pinning |
| --- | --- | --- |
| `k3d` | v5.9.0 SDK hit a Docker client type conflict in the prototype build; CLI is supported | GitHub release; expected SHA-256 pinned in `pins.go` (the release ships only `checksums.txt`, no signature or attestation) |
| `terraform` | the module targets the pinned binary, not internals | plain HTTPS from `releases.hashicorp.com`; SHA-256 verified against the published `SHA256SUMS` values (the same values `mise.lock` carries) |

- Cache: `~/.cache/atlas/bin/<tool>-<version>`; `atlas tools prune` removes versions older than the two current pins.
- Pins live in one Go file (`cli/atlas/internal/tools/pins/pins.go`), aligned with `mise.toml` where the same tool is pinned. Renovate updates k3d through a `customManagers` regex rule. Each pin is one line with a `// renovate:` comment naming the datasource and repository. k3d has one entry per platform, each with `currentValue` (tag) and `currentDigest` (SHA-256), on the `github-release-attachments` datasource. That datasource finds the current hash in the release's checksum manifest (`checksums.txt` for k3d) and takes the matching line from the new release; without a manifest it downloads the asset and hashes it. A `groupName` puts all k3d platforms in one PR. terraform pins the version plus per-platform SHA-256 from the official `SHA256SUMS` (the same values `mise.lock` carries); version and checksums move together.
- `atlas tools path <tool>` prints the resolved path; `--terraform-bin` overrides terraform only.
- Every download is checksum-verified before execution; failures name the tool, version, and expected checksum.
- k3d publishes no signature, so its `checksums.txt` only guards against corruption. `atlas` therefore never trusts a checksum fetched at runtime from the same release: the per-platform SHA-256 for each pinned k3d version lives in `pins.go`, and the Renovate PR updates it in the same reviewed change. The hash is fixed when that PR merges, so a release asset replaced later fails verification.

### Build, release, and size

| Concern | Decision |
| --- | --- |
| Toolchain | `cli/atlas/go.mod` language version, set by the dependency floor (see Requirement 12); `devbox.json` Go pin is kept equal to it for humans and CI. |
| Build | `CGO_ENABLED=0 go -C cli/atlas build -trimpath -ldflags="-s -w -X main.version=<version>" ./cmd/atlas` |
| CI | A workflow filtered on `cli/atlas/**` with `go-version-file: cli/atlas/go.mod`, like `homepage-checks.yaml` does for its module. |
| Dependencies | Renovate with a repo `renovate.json` (new). `gomod` covers `cli/atlas/go.mod`: weekly, minor and patch grouped, `k8s.io/*` in one group so client-go and apimachinery move together; `toolchain` bumps by default, and the `go` directive bumps through a `packageRules` entry with `rangeStrategy: "bump"`. The regex rule covers `pins.go` (above); the `github-actions` manager covers the new workflow. The `devbox` manager reads `devbox.json`; whether it bumps a `go@<version>` entry is not documented, so Phase 1 checks it and keeps a manual step for the Go pin if it does not. |
| Size | Not promised in this ADR. The dependency probe of 2026-12-09 gives about 81 MiB as a lower bound, most of it client-go plus the 1Password SDK's embedded WASM core (Findings). Phase 1 records the measured size in the PR. |
| Release | Existing semantic-release workflow owns tags and the GitHub Release; GoReleaser attaches archives from that release. No second versioning scheme: Go resolves versions of a module in a subdirectory only from tags prefixed with that directory, so the release job also pushes `cli/atlas/v<version>` on the same commit as `v<version>`. |
| Artifacts | `linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `checksums.txt`, SBOM. |
| Install | Release archive, `go install github.com/<owner>/homelab/cli/atlas/cmd/atlas@v<version>` (resolved through the `cli/atlas/v<version>` tag), and a `mise.toml` entry in Phase 4. No Homebrew tap in v1. |
| Fork safety | No hard-coded runner labels or owner names; `scripts/check-fork-safe-workflows.sh` enforces it. |
| Reproducibility | `-trimpath`, no build-time network access; libraries come from `go.sum`. |

## Error handling

All failures are wrapped in one type so every command reports the same shape:

```go
type ToolError struct {
    Tool      string // "k3d", "docker", "terraform", "kube", "argocd", "secrets"
    Operation string // "cluster.create", "network.create", "apply", "app.wait"
    Cause     error
    Hint      string
}

func (e *ToolError) Error() string { return fmt.Sprintf("%s %s: %s", e.Tool, e.Operation, e.Cause) }
func (e *ToolError) Unwrap() error { return e.Cause }
```

| Component | Typed handling | Hint examples |
| --- | --- | --- |
| k3d (managed CLI) | `*exec.ExitError` + stderr classification | Docker unreachable → "Start Docker"; `already exists` → "Use the existing cluster or delete it with `atlas down --local`"; `port ... in use` → "Free the API port". |
| terraform (`terraform-exec`) | `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`; non-zero exits are `*exec.ExitError` | Provider download, state lock, invalid config. |
| Kubernetes (`client-go`) | `apierrors.IsNotFound`, `IsAlreadyExists`, `IsConflict`, `IsForbidden` | "Resource exists but is not in this target's state; `atlas adopt` is not supported"; "Check RBAC/context". |
| Argo CD (client-go waits) | `apierrors.IsNotFound` on the Application; Deployment conditions; wait timeout | "Application `platform-pocket-id` not created yet; check the root app sync"; "argocd-server not Available after <budget>"; "Application not Healthy; see `atlas status`". |
| Docker (client) | client errors for daemon connection and network create | "Start Docker"; "Network `k3d-<name>` exists with another MTU". |
| sops | wrapped errors; MAC mismatch is the common one | "Wrong age identity or corrupted file". |
| age | `age.ErrIncorrectIdentity`, `*age.NoIdentityMatchError` via `errors.As` | "The configured age key does not match the recipients". |
| 1Password | SDK error for service accounts; Connect HTTP status (401/403/404) for Connect | "Check `OP_SERVICE_ACCOUNT_TOKEN` or `OP_CONNECT_TOKEN`, vault, and item name". |
| State backend (`pg`) | `pgx` connection errors; `terraform` `Workspace is already locked`; `atlas` session lock not acquired; `state pull` decrypt failure | "Postgres unreachable: check `state.pg.conn_str_key`"; "Another `atlas` run holds target `<id>`"; "State passphrase does not decrypt this state". |
| `net/http` waits | timeout/connection errors | "MagicDNS still not answering; Layer 3 would 502". |

Exit codes: `0` success; `1` operational failure; `2` usage/config error (unknown flag or key, invalid target combination, target mismatch with `target.json`, missing or wrong `--confirm`). On SIGINT/SIGTERM `atlas` forwards the signal to the running `terraform` child, waits for it to exit so Terraform can release its own state lock, and only then releases the advisory lock. A second signal kills the child; the lock is still released only after the child is gone.

## Consequences

### Positive

- One native entry point replaces `just` → `examples/complete/justfile` → `examples/justfile.common`; the staged bootstrap becomes testable Go code.
- `examples/` leaves the operational path. The CLI generates its root from `atlas.yaml` and the `terraform/` module, so demo files can change without breaking bootstrap.
- Targets are explicit: local creation only with `--local`, existing clusters via kubeconfig/context/`--config`; one flattened kubeconfig per target means `--context` reaches every provider.
- Per-target state removes the "two clusters, one state" problem and makes concurrent work on different targets safe.
- The runtime surface is small: two managed binaries, no kubectl/argocd/helm/sops/op/gh/jq/yq, and no Argo CD API client. Fewer supply-chain inputs and CVEs.
- Tool pins live in one file instead of `devbox.json` + CI + README drift.

### Negative

- A new Go project to own: dependencies, releases, CVE updates, and a binary that must be measured.
- `terraform` remains an external engine and `k3d` an external binary; the "single binary" goal is one installed artifact, not zero downloads.
- No adoption of existing state: bootstrapping a cluster that already has these resources fails with `already exists` until `atlas adopt` exists.
- Terraform state contains secrets and must be protected; this is inherent to Terraform, not removed by the CLI. On `local` it is plain under `.atlas/` unless encryption is enabled; on `pg` it is always encrypted, and the passphrase becomes one more secret that must not be lost.
- The `pg` backend adds a dependency on a Postgres server outside the clusters and on `pgx` in the binary.
- Two flows exist during Phases 1–3, and they cannot be alternated on the same cluster (see Rollback).
- The `module:` map is validated against `terraform/variables.tf` at runtime; new module inputs still need a config update.
- Clusters created by `atlas up --local` have no Mailpit, so Pocket ID email login codes are unavailable there; the `just` flow keeps Mailpit until it is retired.
- Phase 1 changes the shared module (atuin subdomain default, `extra_env` input, DNSConfig with the relay), which also affects prod.
- Argo CD ingress reachability is no longer checked during bootstrap; a broken Argo CD ingress surfaces later, for users, not in a bootstrap wait. (The `argocd` provider uses a port-forward, so it does not catch it either.)

### Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Staged logic drifts from `just provision` | Medium | High | The exact gates and flags are specified in §8; parity integration runs old and new flows on separate clusters in the same PR. |
| `terraform/` module under OpenTofu | n/a on this line | n/a | The Forgejo line runs `terraform` 1.15.0 (mise) and `atlas` drives the same binary; the OpenTofu question stays a GitHub-line topic. |
| A `terraform` release moves between pin bumps | Low | Medium | The engine is pinned with per-platform SHA-256 from the official `SHA256SUMS`; version and checksums move together. |
| Provider resolution on a fresh root | Low | Medium | First `init` resolves from `registry.terraform.io` (provider versions verified in Findings); `.terraform.lock.hcl` is created inside the target dir. |
| Secret leaked in logs or generated files | Low | High | Secrets only via `TF_VAR_*`; redaction rules; golden test asserts `main.tf.json` contains no secret values. |
| k3d CLI arguments drift from `just k3d-up` | Medium | Medium | Pin k3d 5.9.x; integration test asserts snapshotter, `--disable=servicelb`, and MTU behavior. |
| Air-gapped host cannot download tools | Medium | Medium | Pre-seed `ATLAS_TOOLS_DIR`; `atlas tools path` verifies the cache; no fat build in v1. |
| Application CR status semantics change in a future Argo CD | Low | Medium | Read only `.status.health.status` (the field `just` uses); unknown values are reported, not treated as Healthy. |
| `--context` or path confusion applies a profile to the wrong cluster | Low | High | Flattened single-context kubeconfig, server/CA check against `target.json`, `--confirm <id>` for non-local `down`. |
| Prod state on the `local` backend lives only in one operator's `.atlas/` | Medium | High | Use the `pg` backend for prod; on `local`, back up the target directory as secret material after each apply. |
| `pg` backend: Postgres unavailable, or the state passphrase lost | Low | High | Postgres runs outside the managed clusters and is backed up; the passphrase lives in the secret store with the other inputs. Without either, the state cannot be read and the cluster must be rebuilt or adopted. |
| Owner cost outweighs the justfile benefit | Medium | Medium | Phases are opt-in; stop after Phase 1 if parity is not worth it. |

## Findings (checked 2026-12-08, extended 2026-12-09)

| Item | Finding | Source |
| --- | --- | --- |
| k3d Go SDK | `github.com/k3d-io/k3d/v5/pkg/client` exists (MIT) with `ClusterCreate/Delete/Get/List`, `KubeconfigWrite`. Not embedded: the prototype build (with helm in the tree) failed on a moby/moby vs docker/docker `DeviceRequest` and `BuildCachePrune` mismatch that `replace` did not fix; not re-tested without helm. Few typed errors (`ClusterGetNoNodesFoundError` at `pkg/client/cluster.go:834`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels); no "already exists" sentinel, the CLI calls `ClusterGet` first (`cmd/cluster/clusterCreate.go:146`). | k3d v5.9.0 source; live build |
| client-go | Pure Go; `*errors.StatusError` with working `apierrors.IsNotFound`/`IsAlreadyExists` on a real k3d cluster. Watch: `Until`, `UntilWithSync`, `NewRetryWatcher` (no `watch.WithTimeout`). | client-go live test |
| terraform-exec + terraform | Works with `terraform` via `SetTerraformBinary`. Typed errors: `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`. Non-zero exits: `*exec.ExitError` with stderr. | terraform-exec tfexec/errors.go |
| OpenTofu internals | `internal/` packages; no stable embedding API. Use the binary. | ADR-045 draft PR #162 |
| `tofudl` (2026-12-09) | `v0.0.1` is the only tag (last commit 2026-09-04). API: `New(...ConfigOpt)`, `Downloader.Download`, `DownloadVersion`, `ListVersions`, `DownloadArtifact`, `VerifyArtifact`. `DownloadVersion` always calls `VerifyArtifact`: SHA-256 against `SHA256SUMS`, then `SHA256SUMS` against a GPG signature (bundled key, `ConfigGPGKey` overrides). Mirror support: `NewMirror`, `NewFilesystemStorage`, `ConfigDownloadMirrorURLTemplate`. No cosign check. | `go doc github.com/opentofu/tofudl@v0.0.1`; `downloader_download_version.go:64` |
| k3d release assets (2026-12-09) | Latest `v5.9.0`: seven binaries plus `checksums.txt` (`<sha256>  <file>`). No `.sig`, `.pem`, SBOM, or GitHub attestation (attestations API 404). | `gh api repos/k3d-io/k3d/releases/latest` |
| Renovate (2026-12-09) | `gomod` matches `go.mod` at any depth; `toolchain` updates by default, `go` only with `packageRules` `rangeStrategy: "bump"`. The regex manager updates `currentValue` and `currentDigest` in place in any file (RE2, no lookarounds). `github-release-attachments.getDigest` needs both, parses small release assets as checksum manifests, else downloads assets (sha256/sha512) until it finds the current digest, then maps the file name to the new release. A `devbox` manager exists for `devbox.json` and `devbox.lock`; its handling of `go@<version>` is not documented. The repo has no Renovate or Dependabot config today. | docs.renovatebot.com (gomod, regex, devbox; docs 45.24.6); `lib/modules/datasource/github-release-attachments/index.ts` |
| OpenTofu `pg` backend (2026-12-09) | Options `conn_str` (`PG_CONN_STR`), `schema_name` (`PG_SCHEMA_NAME`, default `terraform_remote_state`), `table_name` (`states`), `index_name`, `skip_*_creation`. One row per workspace; identifiers are quoted with `pq.QuoteIdentifier`. Locking: `pg_try_advisory_lock` on the row id plus a creation lock for new workspaces; errors read `Workspace is already locked: <name>`. `DeleteWorkspace` refuses `default`. Encryption can be configured through the `TF_ENCRYPTION` environment variable (`internal/command/meta_encryption.go`). `terraform/` never reads `terraform.workspace`. | `internal/backend/remote-state/pg/{backend,client,backend_state}.go` at v1.13.11; `grep -r terraform.workspace terraform/` |
| OpenTofu release assets (2026-12-09) | Latest `v1.13.11`: `tofu_1.13.11_SHA256SUMS` plus `.sig`/`.pem` (cosign) and `.gpgsig` (GPG), and the same triplet per archive. `tofudl` uses the GPG path. | `gh api repos/opentofu/opentofu/releases/latest` |
| OpenTofu registry providers (2026-12-09) | All ten module providers are published with a version matching the module constraint and a `linux_amd64` build: `hashicorp/helm` 3.1.1, `hashicorp/kubernetes` 2.38.0, `hashicorp/random` 3.9.1, `hashicorp/aws` 5.100.0, `hashicorp/tls` 4.4.2, `tailscale/tailscale` 0.30.0, `trozz/pocketid` 2.4.2, `coder/coderd` 0.0.31, `argoproj-labs/argocd` 7.18.0, `cloudflare/cloudflare` 5.30.0 (newest matching each). This covers registry availability only, not behaviour under OpenTofu. | `registry.opentofu.org/v1/providers/<ns>/<type>/versions` |
| Argo CD health | `just` reads `.status.health.status` of Application `platform-pocket-id` with kubectl; `argocd app get/wait` read the same status after a login. client-go's dynamic client reads it without a login. | examples/justfile.common |
| Provider kubeconfig (rechecked 2026-12-09) | `helm`/`kubernetes` read `KUBE_CONFIG_PATH`. The `argocd` provider (locked at 7.17.2) has no `kubernetes` block in `terraform/providers.tf`, so it sets no `KubeOverrides` and the port-forward uses client-go's default loading rules: `$KUBECONFIG`, else `~/.kube/config`, with that file's current context. It ignores `KUBE_CONFIG_PATH`, and with no `kubernetes` block it also ignores `KUBE_CTX`. Its `kubernetes` block has no `config_path`. Setting both variables to the same single-context file is therefore required and sufficient. | terraform/providers.tf; `internal/provider/model_provider.go` at v7.17.2 (`if p.Kubernetes == nil { break }`); `examples/complete/.terraform.lock.hcl` |
| Sensitive `extra_env` (2026-12-09) | The cursor module uses `extra_env` in `length()` for the `count` of `kubernetes_secret_v1.cursor_extra_env` and of the `env_from` block (`for_each = [1]`), in `sha256(jsonencode())` for a pod annotation, and as Secret `data`. No `for_each` iterates the map and no output exposes it. A local OpenTofu 1.13.11 plan with a `sensitive = true` map variable, `merge()` with a plain map, `count = length(...) > 0 ? 1 : 0` and the same hash plans without error. The current flow already passes a sensitive-derived map (`yamldecode(data.sops_file.secrets.raw)`). A separate sensitive module input merged in `locals` (Decision §4) needs no `nonsensitive()`. | `terraform/modules/cursor-self-hosted-agents/main.tf:7-8,53,60,133,226`; scratch `tofu plan` |
| Extra root resources | `examples/complete` also has `mailpit.tf` (Mailpit, SMTP ConfigMaps, NetworkPolicy; ADR-023) and expressions in `main.tf` (`atuin-${var.env}`, `merge()` of a secret map, DNSConfig OR relay). SMTP `envFrom` in Pocket ID and Vaultwarden is `optional: true`. | examples/complete/{main,mailpit}.tf; argocd/apps/{pocket-id,vaultwarden}/values.yaml |
| `env` default | `examples/complete/justfile` passes `ENV`, else `DEVPOD_WORKSPACE_ID` (when `DEVPOD=true`), else `HOSTNAME`. | examples/complete/justfile |
| `scripts/secrets-init.sh` | Renders `argocd/**/*.yaml.example` SopsSecret templates into `argocd/**/*.enc.yaml` with gomplate; it does not create the Terraform `secrets.enc.yaml`. | scripts/secrets-init.sh |
| Argo CD Go SDK | `apiclient` pulls `k8s.io/kubernetes` and 15+ `k8s.io/*` modules at `v0.0.0`; `go mod tidy` fails. Not embeddable. | live build |
| sops library | `github.com/getsops/sops/v3/decrypt` is stable; no typed errors (wrapped `fmt.Errorf`, e.g. MAC mismatch). | sops source |
| age library | `filippo.io/age`; `age.ErrIncorrectIdentity` sentinel and `*age.NoIdentityMatchError` via `errors.As`. | age docs |
| 1Password Go SDK (v0.5.0, rechecked 2026-12-09) | Service-account tokens work with `CGO_ENABLED=0`: the SDK runs an embedded 13.4 MB `core.wasm` through Extism, so it needs no C toolchain. Desktop-app auth needs CGO (`shared_lib_core_no_cgo.go` returns an error), so a static `atlas` cannot use it. Connect is not supported; the README roadmap points to `github.com/1Password/connect-sdk-go`. `atlas` keeps calling the Connect REST API directly. | SDK source and README at v0.5.0 |
| Dependency probe (2026-12-09) | One `main.go` importing client-go (`kubernetes`, `clientcmd`, `dynamic`), `sops/v3/decrypt`, `age`, the 1Password SDK, `moby/moby/client`, cobra and `tfexec` builds with `CGO_ENABLED=0 -trimpath -ldflags="-s -w"` on Go 1.26.5 for linux/amd64. Versions: client-go v0.37.4, sops v3.13.3, age v1.4.0, 1Password SDK v0.5.0, moby client v0.6.3, cobra v1.10.2, terraform-exec v0.26.0. Size: 64.5 MiB without the 1Password SDK, 80.9 MiB with a reachable service-account call (the WASM core and its runtime add about 16 MiB). The probe only references most packages, so the real binary will be somewhat larger. Go floor: `go 1.26.0`, set by client-go and apimachinery. | local build in a scratch module; `go.mod` of each dependency |
| helm/gojq/yq/gh | Not used by the bootstrap path: the helm provider runs inside Terraform, and JSON/YAML handling is standard-library or typed. Removed from v1. | examples/justfile.common, examples/complete/justfile |
| Engine binary | The Forgejo line pins `terraform` 1.15.0 in `mise.toml`/`mise.lock` (the toolchain ADR is still a draft on the GitHub line); this ADR follows the line's convention and drives `terraform`, pinned and checksum-verified by `atlas` like `k3d`. | `mise.lock`; `releases.hashicorp.com/terraform/1.15.0/terraform_1.15.0_SHA256SUMS` |
| devbox toolchain | Go 1.24 (below the 1.26 floor, see Requirement 12), terraform 1.15.0, k3d 5.9.0, kubectl 1.33.3, sops 3.11.0, age 1.3.1. | `devbox.json` |

## Decisions (owner, 2026-12-08 and 2026-12-09)

| # | Question | Decision |
| --- | --- | --- |
| 1 | CLI name | **`atlas`** |
| 2 | Implementation style | **Native Go**, not a wrapper around the recipes. Shell-out only where embedding is impossible. |
| 3 | External binaries | **`k3d` and `terraform` only**; downloaded, pinned, checksum-verified, cached. |
| 4 | Config | **Repository `atlas.yaml` is the prod profile used by default**; `--config <path>` replaces it entirely (no merge). |
| 5 | Runtime dependency on `examples/` | **None.** The CLI generates `.atlas/clusters/<id>/main.tf.json` from config + the `terraform/` module; the root-level `coredns_custom` resource is emitted from config (`coredns.enabled`), not copied. |
| 6 | Targets | Existing cluster via `--kubeconfig`/`--context`/existing `KUBECONFIG`; local k3d only with `--local`; only `up` may create a local cluster; no target is an error with a hint. |
| 7 | Default local cluster | **`atlas`**; `--cluster` overrides and requires `--local`. |
| 8 | State | **One state per target**; `local` backend by default, `pg` optional (see #19); no migration from `examples/complete`, no adoption in v1. |
| 9 | Secrets | Decrypted in-process (SOPS+age; 1Password SDK or Connect REST), mapped through `secrets.map` to `TF_VAR_*` (sensitive unless marked `sensitive: false`); missing age file offers `atlas secrets-init`, which creates only the Terraform secrets file. |
| 10 | Argo CD access | **client-go only** (changed 2026-12-09): `argocd-server` Deployment readiness and the Application CR health; no login, no REST, no `argocd` CLI. |
| 11 | Distribution | **One binary + two managed tools**; no fat/offline build in v1. |
| 12 | DR | **Out of scope**; separate ADR for `atlas dr ...`. |
| 13 | Migration | **Cutover, not a shared-state wrapper.** `just` keeps its own root/state; recipes are redirected only after the old cluster/state is retired. |
| 14 | Mailpit (2026-12-09) | **Not reproduced by `atlas`.** Pocket ID email login codes are unavailable on `atlas` k3d clusters. |
| 15 | Wiring expressions (2026-12-09) | **Moved into the module** in Phase 1; `atlas.yaml` holds literals and secret references only. |
| 16 | Prod state (2026-12-09) | The platform has **not** been applied to the prod cluster yet; the prod profile's first apply starts from an empty `.atlas` state. |
| 17 | Code location (2026-12-09) | **`cli/atlas/` with its own `go.mod`**, not a root module: the repo root stays free of Go files, and releases add a `cli/atlas/v<version>` tag for `go install`. The runtime directory `.atlas/` stays at the repo root. |
| 18 | Dependency updates (2026-12-09) | **Renovate**, one tool for `cli/atlas/go.mod`, the k3d version plus per-platform SHA-256 and the terraform version in `pins.go` (regex manager), GitHub Actions and `devbox.json`. Chosen over Dependabot because Dependabot cannot edit `pins.go` and would need a separate workflow, and because Renovate also runs on GitLab and Forgejo/Gitea if the repo leaves GitHub. |
| 19 | State backend (2026-12-09) | **`local` by default, `pg` optional, both in v1** (§11). `pg` stores one workspace per target, requires OpenTofu state encryption (PBKDF2 + AES-GCM via `TF_ENCRYPTION`), and is guarded by an `atlas` session advisory lock for the whole run. The connection string and passphrase come from the secret store. |

### Out of scope / deferred

- `atlas dr ...` (disaster recovery) — separate ADR.
- `atlas adopt` (import existing resources into a target's state).
- Remote backends other than `pg` (S3, GCS, HTTP, Kubernetes).
- A fat/air-gapped binary variant; pre-seeded tool caches cover air-gapped hosts.
- Prod cluster creation (remains `hetzner-k3s` or manual).
- Mailpit and `mailpit-otp` for `atlas` clusters (decision 14).
- Rendering the in-cluster `argocd/**/*.enc.yaml` secrets; `scripts/secrets-init.sh` keeps that job.
