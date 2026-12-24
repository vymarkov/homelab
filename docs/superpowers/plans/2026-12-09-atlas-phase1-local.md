# `atlas up --local` (ADR-046 Phase 1, local path) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

> **Port note (2026-12-24, Forgejo):** This plan is the historical GitHub-line record (`k8s-homelab` PR #180); the body still says `tofu`/`tofudl` and `pocketid_oidc_enabled`. The Forgejo port follows ADR-046 on that line instead: engine `terraform` 1.15.0 (mise pin), staged toggles `argocd_root_app_enabled` + `coder_enabled`, no Pocket ID state gate (ADR-037).

**Goal:** `atlas up --local` creates a k3d cluster and provisions the platform from `terraform/`, ending with Argo CD, Pocket ID and the other apps healthy, run inside a devpod workspace.

**Architecture:** A Go CLI in `cli/atlas/` renders a Terraform JSON root per target under `.atlas/clusters/<id>/`, drives `k3d` and `tofu` as managed binaries, and uses client-go for waits. The staged order is a pure orchestrator over narrow interfaces, so it is unit-tested without a cluster.

**Tech Stack:** Go ≥ 1.26, cobra, client-go, sops/decrypt + age, moby client, terraform-exec, tofudl, hcl/v2 (variables schema).

**Spec:** [ADR-046](../../decisions/ADR-046-bootstrap-cli.md) (accepted 2026-12-09). Each task names the ADR line ranges to read; do not read the whole ADR.

## Scope

This plan is **acceptance-first**: the local path only. Deferred to a second plan (each is already specified in the ADR): existing-cluster targets (`--kubeconfig`/`--context`), 1Password SDK and Connect, the `pg` backend and encryption (§11), `down`/`plan`/`status` (Phase 2), `secrets-init` (Phase 3), prod `atlas.yaml`, Renovate pin rules. Backend is `local` only; `state.backend` is accepted and any other value is a config error.

## Global Constraints

- Module `github.com/vymarkov/homelab/cli/atlas`, `go 1.26.0` in `cli/atlas/go.mod`; build `CGO_ENABLED=0 go -C cli/atlas build -trimpath -ldflags="-s -w" ./cmd/atlas`.
- Never read `examples/` at runtime; `examples/complete` is only a parity fixture.
- Secrets only through `TF_VAR_*` in the child env; never in `main.tf.json`, argv or logs.
- Child env for `tofu`: drop inherited `TF_VAR_*`, `TF_CLI_ARGS*` and every `KUBE_*`; set `KUBECONFIG` = `KUBE_CONFIG_PATH` = the flattened file. `-var` flags go on `apply` only, never on `state list` or `output`.
- Wait budgets (ADR §8): Argo CD Available 60 × 10 s, Application CR 60 × 10 s, MagicDNS 60 × 5 s.
- Docker client import is `github.com/moby/moby/client`. Managed tools: `k3d` and `tofu` only.
- Commit messages follow commitlint (`feat(atlas): …`, `feat(terraform): …`, `ci(atlas): …`). Do not touch `~/.kube/config`. Do not run `terraform apply`/`tofu apply` outside Task 19.
- `tofu init` rewrites the tracked `examples/*/.terraform.lock.hcl` (OpenTofu registry hashes). After every `tofu init`/`validate`, run `git checkout -- 'examples/*/.terraform.lock.hcl'` and never commit lock-file changes. The "redundant empty provider block" validate warning already exists on master.
- Before every Go commit run `gofmt -l cli/atlas` (must print nothing) and `go -C cli/atlas vet ./...`. The orchestrator reviews each commit independently and re-runs the checks; do not report a check as passed unless you ran it and saw the output.
- Subagent context is small: a task must be completable from its own text plus the cited ADR ranges and files.

## Review Focus

1. Secret store key missing or empty with no `default`: error names the key, never the value (Task 6).
2. Inherited `KUBE_HOST`/`KUBE_TOKEN`/`TF_VAR_*` in the operator's shell must not reach `tofu` (Task 12).
3. Re-run after an interrupted first apply continues from the right gate, not from scratch (Task 15).
4. Two `atlas up` on the same target: the second exits non-zero without touching state (Task 14).
5. A k3d cluster left over from a deleted `.atlas/` must not be silently re-provisioned over unknown state (Task 15).

---

## Phase A: module changes (keeps `just` working)

### Task 1: Atuin subdomain defaults to `atuin-<env>` in the module

**Files:** Modify `terraform/variables.tf:50-54`, `terraform/cloudflare.tf:21,28`, `examples/complete/main.tf:121`.
Read: ADR lines 300-325.

- [ ] **Step 1:** In `terraform/variables.tf` change `atuin_public_subdomain` default from `"atuin"` to `""`; update the description to say empty means `atuin-<env>`.
- [ ] **Step 2:** In `terraform/cloudflare.tf` add `atuin_subdomain = var.atuin_public_subdomain != "" ? var.atuin_public_subdomain : "atuin-${var.env}"` to the locals and use it at lines 21 and 28 instead of the variable.
- [ ] **Step 3:** Delete the `atuin_public_subdomain = "atuin-${var.env}"` line from `examples/complete/main.tf`.
- [ ] **Step 4:** Run `cd examples/complete && tofu init -backend=false -input=false && tofu validate`. Expected: `Success! The configuration is valid.`
- [ ] **Step 5:** `git commit -m "feat(terraform): default atuin subdomain to atuin-<env>"`

### Task 2: DNSConfig turns on with the T3 relay

**Files:** Modify `terraform/tailscale-dns.tf:7`, `terraform/backstage.tf:403`, `examples/complete/main.tf:15,72,152`.
Read: ADR lines 300-325.

**Interfaces:** Produces `local.tailscale_dnsconfig_effective` in `terraform/locals.tf` (`var.tailscale_dnsconfig_enabled || var.t3_relay_enabled`).

- [ ] **Step 1:** Add the local; use it in `tailscale-dns.tf:7` and in the `backstage.tf:403` condition.
- [ ] **Step 2:** In `examples/complete/main.tf` drop `k3d_tailscale_dnsconfig`'s `|| var.t3_relay_enabled` and pass `tailscale_dnsconfig_enabled = var.tailscale_dnsconfig_enabled`; keep the root `coredns_custom` count on `var.tailscale_dnsconfig_enabled || var.t3_relay_enabled` (the renderer in Task 9 mirrors it).
- [ ] **Step 3:** `tofu validate` in `examples/complete`. Expected: valid.
- [ ] **Step 4:** `git commit -m "feat(terraform): enable DNSConfig when the T3 relay is on"`

### Task 3: Sensitive `cursor_extra_env_secret` module input

**Files:** Modify `terraform/variables.tf` (new variable), `terraform/cursor-self-hosted-agents.tf:16`, `terraform/modules/cursor-self-hosted-agents/{variables.tf,main.tf:7-8,60}`, `examples/complete/main.tf:129-132`.
Read: ADR Findings row "Sensitive `extra_env`" (grep it).

**Interfaces:** Produces root variable `cursor_extra_env_secret` (`map(string)`, `sensitive = true`, default `{}`) and the module input of the same name.

- [ ] **Step 1:** Add the variable at root and in the nested module. In the module add `local.extra_env = merge(var.cursor_extra_env_secret, var.config.extra_env)` and use it for `extra_env_enabled`, the hash and the Secret `data`.
- [ ] **Step 2:** In `examples/complete/main.tf` pass `cursor_extra_env_secret = local.secrets.cursor.extra_env` and leave `extra_env = { KUBE_CONFIG_PATH = "/workspace/kubeconfig" }`.
- [ ] **Step 3:** `tofu validate` in `examples/complete`; expected valid. Also run `tofu -chdir=terraform/modules/cursor-self-hosted-agents init -backend=false && tofu -chdir=terraform/modules/cursor-self-hosted-agents validate`.
- [ ] **Step 4:** `git commit -m "feat(terraform): add sensitive cursor_extra_env_secret input"`

## Phase B: CLI foundation

### Task 4: Module scaffold, toolchain pin, CI, gitignore

**Files:** Create `cli/atlas/go.mod`, `cli/atlas/cmd/atlas/main.go`, `cli/atlas/internal/cmd/root.go`, `.github/workflows/atlas-ci.yaml`. Modify `mise.toml` and `mise.lock` (Go `1.24.13` → `1.26.5`; ADR-051 replaced Devbox with mise), `.gitignore` (`.atlas/`).
Read: ADR lines 692-727.

**Interfaces:** Produces `cmd.NewRoot(version string) *cobra.Command` with persistent flags `--config string`, `--env string`, `--log-format string`, `--verbose`, `--quiet`.

- [ ] **Step 1:** Test `internal/cmd/root_test.go::TestRootVersionFlag`: executing `atlas --version` prints `atlas dev`.
- [ ] **Step 2:** Run `go -C cli/atlas test ./...`. Expected: FAIL (no package).
- [ ] **Step 3:** Implement the scaffold; `main.go` passes `-X main.version`. Workflow runs `go test`, `go vet` and the build with `go-version-file: cli/atlas/go.mod`, path filter `cli/atlas/**`, runner labels copied from `homepage-checks.yaml` (fork-safe rule: `scripts/check-fork-safe-workflows.sh` must pass).
- [ ] **Step 4:** `go -C cli/atlas test ./... && bash scripts/check-fork-safe-workflows.sh`. Expected: PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): scaffold cli module, CI and Go 1.26 pin"`

### Task 5: Config schema and loader

**Files:** Create `cli/atlas/internal/config/{config.go,config_test.go}`, `testdata/valid.yaml`.
Read: ADR lines 279-333 and 501-504.

**Interfaces:** Produces
```go
type Config struct { Version int; Target Target; Secrets Secrets; State State; CoreDNS CoreDNS; Module map[string]any }
func Load(path string) (*Config, error)           // unknown keys => error naming the key
func (c *Config) Validate() error                 // version==1, secrets.provider=="sops", state.backend in {"", "local"}
```
`Secrets.Map` is `map[string]MapEntry{Key string; HasDefault bool; Default *string; Sensitive bool}`; a bare string entry decodes to `Sensitive:true`; `default: null` gives `HasDefault:true, Default:nil`; unknown fields inside an entry are an error (done in commit f4aff8a).

- [ ] **Step 1:** Tests: `TestLoadValid` (testdata parses, `Sensitive` defaults true), `TestLoadUnknownKeyNamesKey`, `TestValidateRejectsPGBackend` (error mentions "not supported in this version").
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement with `yaml.v3` and `KnownFields(true)`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): atlas.yaml schema and loader"`

### Task 6: Secrets provider (sops + age) and map resolution

**Files:** Create `cli/atlas/internal/secrets/{secrets.go,sops.go,secrets_test.go}`, `testdata/secrets.enc.yaml` (encrypted with a throwaway age key committed as `testdata/age.key`).
Read: ADR lines 358-375.

**Interfaces:** Consumes `config.Secrets`. Produces
```go
type Store interface{ Lookup(dotted string) (string, bool, error) }
func OpenSOPS(file string) (Store, error)                       // age key from SOPS_AGE_KEY or SOPS_AGE_KEY_FILE
type Resolved struct{ Name, Value string; Sensitive, Null bool } // Null: key missing and `default: null`; no TF_VAR is set and the root variable defaults to null
func Resolve(s Store, m map[string]config.MapEntry) ([]Resolved, error)
```

- [ ] **Step 1:** Tests: `TestResolveDottedKey`, `TestResolveDefaultUsedWhenMissing`, `TestResolveMissingErrorNamesKeyNotValue`, `TestResolveEmptyValueWithoutDefaultFails` (Review Focus 1), `TestResolveNullDefaultSetsNull` (missing key + `default: null` => `Null:true`, no error).
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** `OpenSOPS` uses `decrypt.File(path, "yaml")` then `yaml.Unmarshal` into `map[string]any`; `Lookup` walks dotted segments. Error strings contain the key only.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): sops/age secret store and map resolution"`

### Task 7: Module variable schema and drift test

**Files:** Create `cli/atlas/internal/modschema/{schema.go,schema_test.go}`, generated `schema.json`.
Read: ADR lines 308-312.

**Interfaces:** Produces
```go
type Var struct{ Name string; Required, Sensitive bool }
func FromDir(dir string) ([]Var, error)                    // parses terraform/variables.tf with hclparse
func CheckInputs(vars []Var, module map[string]any, secrets []string, rendered []string) error
// module keys and secrets names must exist in vars; a key in both module and secrets => error;
// a required var (no default) must be in module, secrets or rendered (rendered = names the renderer
// itself provides as root variables: env, argocd_root_app_enabled, pocketid_oidc_enabled, coder_enabled)
```

- [ ] **Step 1:** Tests: `TestFromDirFindsEnvAndSensitive` (reads `../../../../terraform`), `TestCheckInputsUnknownKey`, `TestCheckInputsMissingRequired`, `TestSchemaJSONUpToDate` (regenerates and compares with `schema.json`; message says "run go generate").
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement; add `//go:generate` writing `schema.json`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): module variable schema with drift test"`

### Task 8: Target resolution and flattened kubeconfig (local)

**Files:** Create `cli/atlas/internal/target/{target.go,target_test.go}`.
Read: ADR lines 254-278, 334-345.

**Interfaces:** Produces
```go
type Target struct{ ID, Dir, Kubeconfig string; Local bool; K3dName string }
func ResolveLocal(repoRoot, k3dName string) (Target, error)   // ID "local-<name>", Dir <root>/.atlas/clusters/<id>, mode 0700
func FlattenKubeconfig(raw []byte, contextName, out string) error // single-context file, current-context set, mode 0600
type Record struct{ Server, CAFingerprint string }
func (t Target) CheckRecord(r Record) error                    // first use writes target.json; mismatch => error
func RecordFromKubeconfig(raw []byte, contextName string) (Record, error) // Server URL + sha256 hex of the cluster CA data
```

- [ ] **Step 1:** Tests: `TestResolveLocalID`, `TestFlattenKeepsOnlySelectedContext`, `TestCheckRecordMismatchRefuses`, `TestDirIs0700`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement with `clientcmd` load/`MinifyConfig`/`Flatten`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): target resolution and flattened kubeconfig"`

### Task 9: Terraform root renderer

**Files:** Create `cli/atlas/internal/render/{render.go,render_test.go}`, `testdata/golden/main.tf.json`.
Read: ADR lines 334-357.

**Interfaces:** Consumes `config.Config`, `[]secrets.Resolved`, `modschema.Var`. Produces
```go
func Render(c *config.Config, res []secrets.Resolved, vars []modschema.Var) ([]byte, error)
```
Decisions fixed after review: `module:` must set `env` and the three staged toggles (error "module.<name> must be set in atlas.yaml" otherwise) because root variable defaults come from config; secret inputs are string-valued only, so a map-valued input such as `cursor_extra_env_secret` is left unset in `dev.yaml` (default `{}`) and handled in a follow-up; a `Null` resolved secret becomes a root variable with `default = null` and gets no `TF_VAR`.
Output: `module "k8s"` with `source = "../../../terraform"`; root variables `env`, `argocd_root_app_enabled`, `pocketid_oidc_enabled`, `coder_enabled`, and one variable per resolved secret (`sensitive` per entry); `output`s `argocd_url`, `pocket_id_app_url`, `homepage_url` (nonsensitive) and `argocd_admin_password` (sensitive); `kubernetes_config_map_v1.coredns_custom` when `coredns.enabled`, count `1` iff `tailscale_dnsconfig_enabled || t3_relay_enabled` in `module`; `terraform.backend.local.path = "terraform.tfstate"`.

- [ ] **Step 1:** Tests: `TestRenderGolden`, `TestRenderNeverContainsSecretValues` (render with value `S3CR3T`, assert absent), `TestRenderCoreDNSCountFollowsRelay`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Build maps and `json.MarshalIndent` with sorted keys.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): render terraform json root"`

### Task 10: Managed tools (k3d, tofu)

**Files:** Create `cli/atlas/internal/tools/{tools.go,tools_test.go}`, `pins/pins.go`.
Read: ADR lines 692-712, Findings rows "tofudl", "k3d release assets".

**Interfaces:** Produces
```go
var K3d = struct{ Version string; SHA256 map[string]string }{ "v5.9.0", /* linux/amd64, linux/arm64, darwin/amd64, darwin/arm64 from the release checksums.txt */ }
var TofuVersion = "1.13.11"
func Ensure(ctx context.Context, cacheDir, tool string) (path string, err error) // "k3d" | "tofu"; cached at <cacheDir>/<tool>-<version>
func verifySHA256(data []byte, want string) error
```

- [ ] **Step 1:** Tests: `TestVerifySHA256Mismatch`, `TestEnsureUsesCache` (pre-seeded file, no network), `TestEnsureUnknownTool`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** k3d: download `k3d-<os>-<arch>` from the GitHub release and check against the pinned hash. tofu: `tofudl.New().DownloadVersion`. Write the binary `0755` via temp file + rename. Fill the pinned hashes by running `gh release download v5.9.0 -R k3d-io/k3d -p checksums.txt -O -`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): managed k3d and tofu binaries"`

### Task 11: Docker preflight and k3d wrapper

**Files:** Create `cli/atlas/internal/cluster/docker/docker.go`, `cli/atlas/internal/cluster/k3d/k3d.go` and their tests.
Read: ADR lines 382-392 (step 2) and `examples/complete/justfile` lines 45-110 (reference only).

**Interfaces:** Produces
```go
// package docker
type Info struct{ Driver string }
func Daemon(ctx context.Context) (Info, error)
func EnsureNetwork(ctx context.Context, name string, mtu int) error   // k3d-<name> bridge if missing
func HostMTU() (int, error)                                          // /proc/net/route default NIC + /sys/class/net/<nic>/mtu
// package k3d
type Cluster interface{ Exists(ctx context.Context, name string) (bool, error); Create(ctx context.Context, name string, extra []string) error; Kubeconfig(ctx context.Context, name string) ([]byte, error) }
func New(bin string) Cluster
func CreateArgs(name, driver string) []string                         // pure; adds --snapshotter=native on vfs, always --disable=servicelb
```

- [ ] **Step 1:** Tests (pure only): `TestCreateArgsVFS`, `TestCreateArgsOverlay`, `TestHostMTUParsesRouteTable` (fixture text).
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement; `Exists` runs `k3d cluster get <name>` and treats a non-zero exit as absent.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): docker preflight and k3d wrapper"`

### Task 12: Tofu engine wrapper and child environment

**Files:** Create `cli/atlas/internal/tofu/{tofu.go,env.go,tofu_test.go}`.
Read: ADR lines 254-278, 410-423.

**Interfaces:** Produces
```go
func ChildEnv(parent []string, kubeconfig string, tfvars map[string]string) []string
type Engine interface{ Init(ctx) error; StateList(ctx) ([]string, error); Apply(ctx context.Context, vars map[string]string) error; Output(ctx, name string) (string, error) }
func New(bin, dir string, env []string) (Engine, error)   // terraform-exec; SetEnv(env)
```

- [ ] **Step 1:** Tests: `TestChildEnvDropsInheritedKubeAndTF` (parent has `KUBE_HOST`, `KUBE_TOKEN`, `TF_VAR_x`, `TF_CLI_ARGS_plan`, `PATH`; result keeps only `PATH`), `TestChildEnvSetsBothKubeconfigVars`, `TestChildEnvAddsTFVarPrefix`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement; `Apply` passes `tfexec.Var("k=v")` per entry plus `-auto-approve`; `StateList` and `Output` take no vars.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): tofu engine wrapper with scrubbed child env"`

### Task 13: Kubernetes waits (client-go)

**Files:** Create `cli/atlas/internal/kube/kube.go`, `cli/atlas/internal/argocd/argocd.go`, tests using `fake` clientsets.
Read: ADR lines 382-399 (steps 7-14).

**Interfaces:** Produces
```go
type Kube interface{ DeploymentAvailable(ctx, ns, name string) (bool, error); ConfigMapValue(ctx, ns, name, key string) (string, bool, error); AppHealth(ctx context.Context, name string) (string, bool, error) } // AppHealth: Application in ns argocd, .status.health.status; found=false when the CR is absent
func New(kubeconfig string) (Kube, error)
func Poll(ctx context.Context, tries int, every time.Duration, f func() (bool, error)) error
```

- [ ] **Step 1:** Tests with fake dynamic/typed clients: `TestAppHealthHealthy`, `TestAppHealthMissingCR`, `TestPollStopsOnTrue`, `TestPollTimesOut`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement with `dynamic` for the Application (`argoproj.io/v1alpha1`, `applications`).
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): client-go readiness checks"`

### Task 14: Per-target lock

**Files:** Create `cli/atlas/internal/lock/{lock.go,lock_test.go}`.
Read: ADR lines 585-600.

**Interfaces:** Produces `func Acquire(path string) (release func(), err error)` using `flock(LOCK_EX|LOCK_NB)`; held error says another atlas process holds the target.

- [ ] **Step 1:** Tests: `TestSecondAcquireFails`, `TestReleaseAllowsReacquire` (Review Focus 4).
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement with `golang.org/x/sys/unix`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): per-target advisory lock"`

## Phase C: orchestration and acceptance

### Task 15: Staged orchestrator

**Files:** Create `cli/atlas/internal/bootstrap/{bootstrap.go,bootstrap_test.go}`.
Read: ADR lines 382-399, 585-600; Review Focus 3 and 5.

**Interfaces:** Consumes `tofu.Engine`, `kube.Kube`, `k3d.Cluster`. Produces
```go
type Deps struct{ Cluster k3d.Cluster; Engine tofu.Engine; Kube kube.Kube; Render func() error; Sleep func(time.Duration) }
type Options struct{ Local bool; K3dName string; StateHasData bool }
func Run(ctx context.Context, d Deps, o Options) error
```
Order: (local) cluster ensure → `Render` → `Engine.Init` → `StateList` → gates from ADR §8 steps 4-9 (apply vars exactly as written there) → Argo CD Deployment `argocd-server` Available → Application `platform-pocket-id` Healthy → MagicDNS wait on ConfigMap `pocket-id-public` key `APP_URL` in ns `pocket-id` → final full apply. If the k3d cluster is absent and `StateHasData` is true, return an error telling the operator to run `atlas down --local` (Review Focus 5).

- [ ] **Step 1:** Tests with fakes recording calls: `TestFreshRunStageOrder` (asserts the exact apply var sets), `TestResumeSkipsAppliedGates` (state list contains `helm_release.argocd[0]`), `TestPocketIDFullApplyShortCircuit`, `TestOrphanedStateRefusesToCreate`, `TestWaitTimeoutPropagates`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement `Run` as straight-line code over the interfaces; no sleeps outside `Deps.Sleep`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): staged bootstrap orchestrator"`

### Task 16: `up` and `provision` commands, wiring

**Files:** Create `cli/atlas/internal/cmd/{up.go,provision.go,wire.go}`, `up_test.go`.
Read: ADR lines 452-504.

**Interfaces:** Produces `up --local [--k3d-name atlas] [--config atlas.yaml] [--env]`; `up` without `--local` exits 2 with a hint; `provision` is accepted but returns exit 2 "existing-cluster targets are not in this build". Wiring order: load config → open secrets → `Resolve` → `modschema.FromDir` + `CheckInputs` → `ResolveLocal` → `lock.Acquire` → `tools.Ensure` ×2 → `bootstrap.Run`. Exit codes per ADR (0/1/2).

- [ ] **Step 1:** Tests: `TestUpWithoutLocalExits2`, `TestUpMissingSecretsFileHintsAndExits2`, `TestProvisionNotYetSupported`.
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement; on missing `secrets.file` print how to create it by hand (`age-keygen`, `sops --encrypt`) and the keys `secrets.map` needs.
- [ ] **Step 4:** `go -C cli/atlas test ./... && go -C cli/atlas vet ./...`. Expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): up and provision commands"`

### Task 17: `dev.yaml` profile and sops rule

**Files:** Create `dev.yaml` (repo root), `cli/atlas/internal/config/dev_test.go`. Modify `.sops.yaml` (rule for `^secrets\.enc\.yaml$`).
Read: ADR lines 300-333; `examples/complete/main.tf` and `examples/complete/mailpit.tf` for the values.

- [ ] **Step 1:** Test `TestDevYAMLLoadsAndMatchesModuleSchema` (loads `dev.yaml`, runs `modschema.CheckInputs` against `terraform/`; no Mailpit keys).
- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Write `dev.yaml` with `coredns.enabled: true`, `nameserver_ip: 10.43.0.20`, `module.env: sandbox`, and the literal module inputs the example uses minus Mailpit; every secret input goes in `secrets.map`.
- [ ] **Step 4:** Run; expected PASS.
- [ ] **Step 5:** `git commit -m "feat(atlas): dev profile and sops rule for root secrets"`

### Task 18: Docs and ADR status

**Files:** Modify `docs/k3d-dev-cluster.md` (add an `atlas up --local` section), `AGENTS.md` (one line: local k3d apply is also allowed through `atlas`).

- [ ] **Step 1:** Write the sections; mention the root `secrets.enc.yaml` prerequisite and `.atlas/` being secret material.
- [ ] **Step 2:** `git commit -m "docs: document atlas up --local"`

### Task 19: Acceptance on a devpod workspace (owner-gated)

**Not for Qwen subagents.** Run by the owner or the planning session after Tasks 1-18 are merged. Needs a free devpod workspace (use the `devpod-lease` skill), a root `secrets.enc.yaml` with an age key, and Docker in the workspace.

- [ ] **Step 1:** In the leased workspace: `CGO_ENABLED=0 mise exec -- go -C cli/atlas build -o ../../atlas ./cmd/atlas`.
- [ ] **Step 2:** `./atlas up --local --config dev.yaml`. Expected: exit 0; the cluster `atlas` exists; Argo CD `argocd-server` Available; `platform-pocket-id` Healthy; the URLs from the outputs print.
- [ ] **Step 3:** Re-run the same command. Expected: exit 0, no new apply stages (gates skip), same URLs.
- [ ] **Step 4:** `./atlas up --local` twice at once. Expected: the second exits non-zero with the lock message.
- [ ] **Step 5:** Record outputs in the PR; release the workspace lease.

## Self-review

- **Spec coverage:** Phase 1 items present: config, renderer, target (local), k3d lifecycle, secrets (sops), orchestrator, `up`/`provision`, module changes, `dev.yaml`, `.gitignore`, CI, Go pin. Deferred items are listed under Scope.
- **Type consistency:** `config.MapEntry`, `secrets.Resolved`, `modschema.Var`, `tofu.Engine`, `kube.Kube`, `k3d.Cluster` are defined once and used by name in Tasks 9, 15, 16.
- **Proportion:** the plan lists signatures and test names; bodies are left to the executor.
