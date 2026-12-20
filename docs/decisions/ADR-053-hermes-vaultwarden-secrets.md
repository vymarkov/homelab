# ADR-053: Source Hermes leader secrets from Vaultwarden

- Status: Accepted (owner, 2026-12-20)
- Date: 2026-12-20
- Deciders: owner
- Related:
  - [ADR-005](ADR-005-sops-in-cluster.md) and [ADR-052](ADR-052-eso-sops-provider.md) (SOPS-backed Kubernetes Secret delivery; ADR-052 is still Proposed, so ADR-005 remains the live policy)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (sync waves order Applications by convention only)
  - [ADR-015](ADR-015-stakater-reloader.md) (reload on Kubernetes resource changes)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (shared `platform-apps`; no runtime Secret isolation)
  - [ADR-029](ADR-029-hermes-agent.md) (Hermes leader deployment)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (the DR hold is a Git change, not a live patch)
  - [ADR-041](ADR-041-bitwarden-vaultwarden.md) (Vaultwarden deployment and Pocket ID SSO)
  - [ADR-047](ADR-047-litellm-gateway.md) (LiteLLM gateway)

## Context

Hermes leader gets three runtime credentials through Terraform-owned Secret
[`hermes-leader`](../../terraform/hermes-agent.tf) on `master`. The LiteLLM MCP integration in
[PR #17](https://github.com/vymarkov/homelab/pull/17) adds a fourth and
documents a manual `/opt/data/.env` entry for MCP header interpolation.
That entry must be recreated if the Hermes PVC is rebuilt. In this thread
the owner chose Vaultwarden as the proposed source for all four credentials;
this ADR records that choice and stays Proposed until the owner accepts it.
The Hermes implementation PR starts only after PR #17 is merged.

### Findings (checked 2026-12-20)

- The deployment pins open-source Hermes Agent v0.23.0 and the `jyje/hermes-agent`
  chart 1.23.0 (`fullnameOverride: hermes-leader`). Hermes documents external
  sources that populate its secret scope at startup.
  [Helm values](../../argocd/apps/hermes-agent/values.yaml) · [Hermes secrets](https://hermesagent.com/docs/user-guide/secrets)
- MCP `${VAR}` interpolation calls `get_secret`. For a single-profile
  (non-multiplexed) gateway, a name missing from the profile scope falls
  through to `os.environ`. The code therefore does not confirm the PR #17
  observation that container env from `extraEnvFrom` was invisible to MCP
  interpolation; the cause of that observation is unknown and is a k3d gate.
  [MCP interpolation](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/tools/mcp_tool_config.py) · [Secret scope](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/agent/secret_scope.py)
- Source precedence in v0.23.0 (`apply_all`): names in
  `secrets.preserve_existing` keep an existing value even against
  `override_existing: true`; otherwise an existing `.env` or shell value wins
  unless the winning source sets `override_existing: true`; across sources the
  first claim wins. The plugin skips an empty or invalid field and still
  returns the others, so a partial import is not an error.
  [Registry](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/agent/secret_sources/registry.py) · [Plugin import](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/blob/v1.1.3/vaultwarden_source.py)
- A Hermes process fetches external sources once and keeps the previous
  values when a later re-read fails. The cron scheduler resets that cache and
  re-reads sources; other consumers have no proven refresh without a restart.
  The API server adapter refuses to start without a usable `API_SERVER_KEY`.
  Chart readiness is a TCP probe on the service port, so a pod can be Ready
  with no credentials loaded.
  [env_loader](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/hermes_cli/env_loader.py) · [Cron scheduler](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/cron/scheduler.py) · [API server](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/gateway/platforms/api_server.py) · [Chart 1.23.0](https://jyje.github.io/hermes-agent-helm/hermes-agent-1.23.0.tgz)
- The OSS `bw` 2026.6.0 refuses any server URL that is not HTTPS (`Insecure
  URL not allowed`). The in-cluster Vaultwarden endpoint must therefore be the
  Tailscale HTTPS name, as this ADR already says. Vaultwarden 1.37.5 requires a
  verification token at registration (returned without SMTP) and an RSA key
  pair on the account before `bw` can log in.
- The MIT-licensed community plugin v1.1.3 requires Hermes 0.22.7 or later
  (`plugin.yaml`) and uses the official Password Manager CLI `bw` over HTTPS.
  It requires an API client ID and secret, a master password and one or more
  item UUIDs. It imports every eligible hidden custom field from those items
  and never downloads `bw`. Default lookup is `$HERMES_HOME/bin/bw`, then
  `PATH`; the `binary` parameter overrides that path. Plugin default
  `override_existing` is `true`. Tested `bw` is `@bitwarden/cli` 2026.6.0 or
  later. v1.1.3 `pyproject.toml` declares no `hermes_agent.plugins` entry
  point, so pip discovery is not available for this release. Hermes v0.23.0
  discovers user plugins in `$HERMES_HOME/plugins/`. The chart mounts the PVC
  at `HERMES_HOME=/opt/data`. Chart `extraVolumeMounts` attach to the main
  container only; an initContainer that fills a volume must declare its own
  mounts. User plugins stay disabled until named in `plugins.enabled`.
  v0.23.0 `plugins.auto_apply` defaults to `false`. Plugin secret sources
  register only after `discover_plugins()` runs; `load_hermes_dotenv()` does
  not call it. The plugin keeps its `bw` session under `runtime_dir` and
  reuses it across processes of the same task. The tag `v1.1.3` is an
  annotated tag for commit `37c1fd69fb0a1167b93c6a1ea7078b7c86ee3c3a`; the
  plugin directory holds `plugin.yaml`, `__init__.py`, `_config.py`,
  `_runtime.py`, `vaultwarden_source.py` and `LICENSE`.
  [Plugin v1.1.3](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/blob/v1.1.3/README.md) · [plugin.yaml](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/blob/v1.1.3/plugin.yaml) · [pyproject.toml](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/blob/v1.1.3/pyproject.toml) · [Hermes catalog entry](https://hermesagent.com/marketplace/vaultwarden-secret-source) · [Plugin discovery](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/hermes_cli/plugins_discovery.py) · [plugins.auto_apply](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/hermes_cli/plugins_cadence.py) · [Chart 1.23.0](https://jyje.github.io/hermes-agent-helm/hermes-agent-1.23.0.tgz)
- The pinned image
  `docker.io/nousresearch/hermes-agent:v0.23.0@sha256:adb7890916de63245523492be8f68f9d2095fecbec4e2a6dab7960381f0fc002`
  (`linux/amd64`, Debian 13, glibc 2.41) ships Node 26.12.1 and npm 12.0.2,
  has `curl` but no `unzip` and no `bw` on `PATH` (two independent checks),
  and has no `mise`. Release `cli-v2026.6.0` publishes two Linux builds per
  architecture: `bw-linux-*` (commercial) and `bw-oss-linux-*`. The
  commercial build falls under the Bitwarden licence, which allows internal
  development and testing in a non-production environment only and forbids
  distributing it (§2.1, §2.3); a public ghcr image is distribution. The
  `aqua:bitwarden/clients` mise backend selects the commercial asset for
  versions up to 2026.10.1. The `github:bitwarden/clients` backend with
  `version = "cli-v2026.6.0"` and `asset_pattern = "bw-oss-linux-2026.6.0.zip"`
  installs the OSS build (checked: `bw 2026.6.0` runs, `mise lock` records
  its URL and SHA-256). The binary needs glibc 2.28 or later (amd64). The
  repo sets `lockfile = true`. Whether plugin v1.1.3 works with the OSS build
  is a k3d gate. The plugin v1.1.3 release has no downloadable assets, only
  the git tag, so mise cannot install it.
  [Hermes values](../../argocd/apps/hermes-agent/values.yaml) · [Bitwarden CLI](https://bitwarden.com/help/cli/) · [cli-v2026.6.0](https://github.com/bitwarden/clients/releases/tag/cli-v2026.6.0) · [Bitwarden licence](https://github.com/bitwarden/clients/blob/cli-v2026.6.0/LICENSE_BITWARDEN.txt) · [aqua registry](https://github.com/aquaproj/aqua-registry/blob/main/pkgs/bitwarden/clients/registry.yaml) · [mise.toml](../../mise.toml) · [Plugin release v1.1.3](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/releases/tag/v1.1.3)
- The repo builds its own images under `images/<name>/Dockerfile` with
  `.github/workflows/build-<name>-image.yml`: pull requests build without
  pushing; a push to `master` or `workflow_dispatch` publishes
  `ghcr.io/<repo>/<name>:sha-<7>`, never `latest`, amd64 only, base image by
  digest. The `verdaccio` and `t3-code-relay` packages pull anonymously; a new
  package is private until its owner makes it public. GitHub runs
  `workflow_dispatch` only for a workflow file that exists on the default
  branch, so a new image workflow cannot be dispatched from its own PR
  branch. `images/gha-runner` pins `MISE_VERSION` and runs
  `mise install --locked`. The verdaccio image builds from its own directory;
  the gha-runner image builds from the repo root (`context: .`).
  [verdaccio workflow](../../.github/workflows/build-verdaccio-image.yml) · [verdaccio Dockerfile](../../images/verdaccio/Dockerfile) · [gha-runner Dockerfile](../../images/gha-runner/Dockerfile) · [workflow_dispatch](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
- Hermes v0.23.0 has no command that lists which secret names are set and by
  which source: `hermes secrets` registers only the Bitwarden and 1Password
  sources, and `get_secret_source(name)` exists only inside a process.
  [env_loader](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/hermes_cli/env_loader.py) · [secrets subcommand](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/hermes_cli/subcommands/secrets.py)
- The Hermes image start hook generates a random `API_SERVER_KEY` and appends
  it to the PVC `.env` when the container env carries none and `.env` has no
  non-empty one; a key in the container env is never overwritten. After
  `extraEnvFrom` is removed the key is therefore generated, not absent.
  [stage2-hook.sh](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/docker/stage2-hook.sh)
- The chart exposes `replicaCount`. Setting `enabled: "false"` in the roster
  entry instead trips the Terraform `hermes_roster` check, which requires
  `hermes_agent_enabled` to match (the check warns and does not block a plan).
  [Roster entry](../../argocd/apps/hermes-agent/roster/leader.yaml) · [Terraform check](../../terraform/hermes-agent.tf) · [Chart 1.23.0](https://jyje.github.io/hermes-agent-helm/hermes-agent-1.23.0.tgz)
- ADR-041 selects self-hosted Vaultwarden 1.37.5 with Pocket ID SSO. The
  workload sets `SSO_ONLY`, disables password signups and allows SSO signups.
  Admin and organisation invites can still register an account in code; this
  ADR creates the Hermes account through SSO. Existing group
  `vaultwarden-users`, client id `vaultwarden` and callback
  `{vaultwarden_url}/identity/connect/oidc-signin` already exist; this change
  adds a Pocket ID user to that group and does not create a new client.
  Organisations and collections are part of Vaultwarden 1.37.5; no paid
  edition is involved. The repository enables Vaultwarden in the k3d overlay
  and leaves it disabled in the production profile. Bitwarden Secrets Manager
  is a separate service and its API is unavailable on Vaultwarden.
  [ADR-041](ADR-041-bitwarden-vaultwarden.md) · [Vaultwarden values](../../argocd/apps/vaultwarden/values.yaml) · [Vaultwarden 1.37.5 features](https://github.com/dani-garcia/vaultwarden/blob/1.37.5/README.md#features) · [Invite registration](https://github.com/dani-garcia/vaultwarden/blob/1.37.5/src/api/core/accounts.rs) · [Pocket ID client](../../terraform/pocketid-oidc.tf) · [Base features](../../argocd/config/features.yaml) · [k3d overlay](../../argocd/config/features.k3d.yaml) · [Production overlay](../../argocd/config/features.prod.yaml) · [Vaultwarden maintainer answer](https://github.com/dani-garcia/vaultwarden/discussions/5702)
- In Vaultwarden 1.37.5, `SSO_ONLY` rejects only the `"password"` grant.
  `"client_credentials"` calls `api_key_login`, does not check `SSO_ONLY`,
  bypasses 2FA and does not recheck Pocket ID group membership. Unlock still
  uses the master password, which SSO does not control.
  Prototype (2026-12-20, throwaway account, not the production account): a
  local Vaultwarden 1.37.5 with `SSO_ONLY=true` behind a TLS proxy. The password
  grant returns 400 "SSO sign-in is required"; the OSS `bw` 2026.6.0
  `login --apikey` succeeds, unlock with the master password succeeds, and a
  wrong master password is refused. Not covered by the prototype: the
  collection ACL (no organisation was created), the plugin, and the pod. The
  k3d gate repeats the check from the pod.
  [Vaultwarden identity.rs](https://github.com/dani-garcia/vaultwarden/blob/1.37.5/src/api/identity.rs)
- Day-2 apps get SopsSecrets through an optional `secretsPath` third source
  in the main ApplicationSet, read from `codeRepoUrl` (the same repo as the
  values). The public `homelab` repo carries no production `*.enc.yaml`
  (ADR-034); `examples/complete` already runs on ESO with dummy ciphertext. Under ADR-052 (Proposed) the same ApplicationSet can instead apply
  `esoSecretsPath`, whose ExternalSecrets make ESO read ciphertext from the
  private secrets repo through `ClusterGitRepository`; Terraform supplies
  `secretsBackend` and `esoSopsCutover`. The `hermes-roster` ApplicationSet
  has only the chart and the values ref, so Hermes has no SOPS-backed Secret
  path today.
  [ADR-034](ADR-034-public-homelab-repo.md) · [k3d example](../../examples/complete/main.tf) · [Main ApplicationSet](../../argocd/bootstrap/applicationset.yaml) · [hermes-roster](../../argocd/bootstrap/hermes-roster-applicationset.yaml) · [Argo Terraform values](../../terraform/argocd.tf)
- Vaultwarden (`app-vaultwarden`) and `hermes-roster` both sit at sync wave
  `10`, and `hermes-roster` syncs automatically. Waves between Applications
  are a convention; each child syncs on its own, so GitOps alone does not
  start Hermes after Vaultwarden.
  [Base features](../../argocd/config/features.yaml) · [hermes-roster](../../argocd/bootstrap/hermes-roster-applicationset.yaml) · [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md)
- Chart 1.23.0 seeds `config.yaml` on the PVC only on first boot
  (`bootstrap.overwrite` defaults to `false`). Setting overwrite to `true`
  replaces `config.yaml` and, when the chart supplies it, `SOUL.md`. A change
  to the Git-managed Hermes configuration does not reach an existing PVC
  without an extra step. The chart's Hermes config lives under `config:` in
  the values; its config-schema migration backs up `.env` to
  `/opt/data/backups/config/.env.pre-chart-migrate.*`. The chart also renders
  ConfigMap `hermes-leader-config` (mounted by the seed-config init) and
  Secret `hermes-leader-env` (chart `envFrom`). Chart checksum annotations on
  the pod template already roll the pod when those two chart objects change.
  Current Reloader annotations name only Terraform `hermes-leader` and
  `hermes-config`. Reloader already watches `platform-apps`.
  [Helm values](../../argocd/apps/hermes-agent/values.yaml) · [Reloader values](../../argocd/platform/reloader/values.yaml) · [Chart 1.23.0](https://jyje.github.io/hermes-agent-helm/hermes-agent-1.23.0.tgz) · [Chart config_migrate.py](https://github.com/jyje/hermes-agent-helm/blob/v1.23.0/charts/hermes-agent/files/config_migrate.py) · [Config backups](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/hermes_cli/config_backups.py)
- `platform-apps` has no runtime Secret isolation: any pod in the namespace
  can mount any Secret there. The plugin README states that UUID filters
  what is imported, the account ACL filters what can be decrypted, and
  Hermes local commands run as the same user and can read `file://`
  bootstrap files, `bw` state and `.env`. Chart `terminal.backend` is
  `local`. Stdio MCP child processes inherit the loaded environment.
  [Shared namespaces](../../docs/agents/shared-namespaces.md) · [Plugin security model](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/blob/v1.1.3/README.md#security-model) · [Hermes values](../../argocd/apps/hermes-agent/values.yaml) · [MCP stdio env](https://github.com/NousResearch/hermes-agent/blob/v0.23.0/tools/mcp_tool_config.py)
- The current ADR-005 exception for Hermes lists three keys in
  `hermes-leader`. `examples/complete` sets `hermes_agent_enabled = false`,
  so a k3d proof must turn Hermes on in the sandbox first. All four
  credentials can be re-issued at their issuers (OpenRouter, Telegram
  BotFather, the Hermes API key itself, a LiteLLM virtual key).
  [Secret exceptions](../agents/secret-exceptions.md) · [k3d example](../../examples/complete/main.tf)

## Options

| Option | Trade-off |
| --- | --- |
| Community Vaultwarden secret source | Reuses the Hermes extension and official Password Manager CLI. Adds a community dependency, a `bw` artifact to deliver and makes credential availability depend on Vaultwarden at load time. |
| Hermes command source with `bw` | Lets the lab map fields explicitly. The lab owns login, unlock, session cleanup and dotenv serialization within the helper's default three-second timeout. [Hermes command helper](https://hermesagent.com/docs/user-guide/secrets/command) |
| Terraform Secret mounted for the Hermes command source | Removes the manual PVC entry with a local file read and avoids a Vaultwarden dependency. Terraform remains the credential source. Use this option as the fallback design if the plugin cannot pass its deployment gates. |
| Native Hermes `bws` source or ESO Bitwarden provider | Both require Bitwarden Secrets Manager. The selected Vaultwarden service exposes Password Manager items. [Hermes Bitwarden source](https://hermesagent.com/docs/user-guide/secrets/bitwarden) · [ESO provider](https://external-secrets.io/latest/provider/bitwarden-secrets-manager/) |
| ESO webhook provider over `bw serve` | Works with Vaultwarden. `bw serve` has no authentication and adds a second Kubernetes secret path beside SopsSecret. [ESO Bitwarden example](https://external-secrets.io/latest/examples/bitwarden/) |
| OpenBao through the ESO HashiCorp Vault provider | Kubernetes Secrets that Reloader can watch. Adds a stateful platform service with its own storage, backup and unseal procedure. Out of scope here; a lab-wide secret store needs its own ADR. [ESO OpenBao](https://external-secrets.io/latest/provider/openbao/) |
| Infisical through its ESO provider | Kubernetes Secrets that Reloader can watch. Adds a self-hosted service with its own database and backup, or an external SaaS dependency. Out of scope for the same reason. [ESO Infisical](https://external-secrets.io/latest/provider/infisical/) |

## Decision

Use the community Vaultwarden plugin for `hermes-leader` in `platform-apps`,
subject to the owner's review of v1.1.3 and approval of the pinned plugin and
`bw` artifacts. This is a narrow exception to the SOPS-backed delivery policy
in ADR-005 (and ADR-052 once that ADR is accepted) for these four runtime
credentials. The implementation PR records it in
[secret-exceptions.md](../agents/secret-exceptions.md) and updates the
existing Hermes entry there. The bootstrap Secret travels the day-2 ESO
path of ADR-052, so the ADR-029 Terraform exception does not grow.

| Vaultwarden field | Consumer |
| --- | --- |
| `OPENROUTER_API_KEY` | OpenRouter model requests |
| `TELEGRAM_BOT_TOKEN` | Telegram gateway |
| `API_SERVER_KEY` | Hermes API server authentication |
| `MCP_GATEWAY_KEY` | LiteLLM MCP authentication header |

`MCP_GATEWAY_KEY` is the consumer to prove first. Before cutover, a k3d
control test with `extraEnvFrom` only and no PVC `.env` entry checks
`${MCP_GATEWAY_KEY}` in the gateway and in the CLI, to explain the PR #17
observation. Cutover then requires the plugin value to interpolate in the
LiteLLM header with the `.env` entry removed and `hermes-leader` detached.
The same gate applies to the fallback command source.

### Vaultwarden account and item

Use a dedicated non-human Vaultwarden account with an empty personal vault
and read-only access to one collection for Hermes. Keep `SSO_ONLY=true`.
While Pocket ID is Healthy, create the account once through a dedicated
Pocket ID user with a verified email in the existing `vaultwarden-users`
group, using client `vaultwarden` and callback
`{vaultwarden_url}/identity/connect/oidc-signin`. Then set its master
password and generate its API key. The owner accepts unattended
`bw login --apikey` for this account: a standing key that bypasses 2FA and
the Pocket ID group check, limited by the read-only collection; k3d must show
login, unlock and collection read from the pod. Use the existing Tailscale
HTTPS endpoint with normal certificate verification.

Configure one item by UUID with exactly the four named hidden fields. The
plugin imports every eligible hidden field as an environment variable that
Hermes commands and stdio MCP children inherit, so anyone who can edit the
item administers the Hermes environment: restrict writers to the owner. The
account's collection permissions determine which items it can read.

### Bootstrap Secret

Deliver the Vaultwarden client ID, client secret and master password as
Secret `hermes-vaultwarden-bootstrap` through ESO (ADR-052) only: extend the
`hermes-roster` ApplicationSet with the main ApplicationSet's
`esoSecretsPath` source and Terraform-supplied `secretsBackend` and
`esoSopsCutover`, so an ExternalSecret reads the ciphertext from the private
secrets repo through `ClusterGitRepository` and the `platform-apps`
SecretStore. The public `homelab` repo holds only the ExternalSecret
template; k3d uses dummy ciphertext as `examples/complete` already does.
There is no SOPS path for this Secret, because the public `codeRepoUrl`
cannot hold production ciphertext (ADR-034). Mount the Secret read-only
through chart `extraVolumes` / `extraVolumeMounts` at
`/run/secrets/hermes-vaultwarden-bootstrap/` with files `client_id`,
`client_secret` and `master_password`, readable by the Hermes UID, and
reference them with absolute `file://` paths in the plugin configuration.

### Artifact image

Build image `images/hermes-vaultwarden-source` with workflow
`.github/workflows/build-hermes-vaultwarden-source-image.yml`, following the
verdaccio and gha-runner patterns: tag `sha-<7>` only, never `latest`, amd64,
every base image by digest, a pinned `MISE_VERSION`, `mise install --locked`,
build context limited to the image directory, values pin the image by digest,
mise itself installed from a release pinned by SHA-256 (not the unpinned
`mise.run` installer).
The image holds only artifacts:

- `bw`, the OSS build, installed by `mise` through
  `github:bitwarden/clients` with `asset_pattern = "bw-oss-linux-<version>.zip"`
  and checksums in a committed `mise.lock`, at a version the owner approves
  (tested floor 2026.6.0). The commercial `bw-linux-*` build is never put in
  the image;
- the plugin directory at commit `37c1fd69fb0a1167b93c6a1ea7078b7c86ee3c3a`
  (tag v1.1.3: `plugin.yaml`, `__init__.py`, `_config.py`, `_runtime.py`,
  `vaultwarden_source.py`, `LICENSE`), which the owner reviews; a tag can
  move, the SHA cannot;
- the credential-check script.

The CI job verifies the plugin commit and the OSS `bw` checksum before it
copies them into the image. The image ships the `bw` licence text
(`LICENSE_GPL.txt`) and copyright notice, and the image description gives the
corresponding source as the `bitwarden/clients` tag `cli-v2026.6.0` (GPLv3 §6).
Non-secret per-profile values `server_url` and `item_ids` live in
`argocd/apps/hermes-agent/values-k3d.yaml` and `values-prod.yaml`, and both
overlays are rendered in the test plan.

The Hermes pod runs an initContainer (chart `extraInitContainers`) from this
image that copies the artifacts into an `emptyDir` and declares its own
mounts. The main container (`hermes-agent`; chart `extraVolumeMounts` attach
to it only) mounts the plugin read-only at
`/opt/data/plugins/vaultwarden-secret-source`, so Hermes v0.23.0 user-plugin
discovery sees it, `bw` at the absolute path set in plugin `binary`, and the
check script at `/opt/hermes-check/check.py`, all executable. Neither
artifact lives on the PVC. Pod start needs no GitHub access: the image comes
from GHCR, and Vaultwarden is reached over the existing Tailscale HTTPS
endpoint. GitHub is reached only by the CI build. Name `vaultwarden-secret-source` in
`plugins.enabled`, set `plugins.auto_apply: false`, and keep `bw` state and
its session on ephemeral storage. The first publish creates a private
package; the owner makes it public once, as for the other lab images. Bumping
`bw` or the plugin is a new PR that regenerates `mise.lock` and shows the
owner the plugin diff. The image directory and its workflow land in the
first implementation PR; a push to `master` publishes `sha-<7>`, and the
Hermes PR pins its digest. The workflow is never dispatched from a PR branch,
because GitHub dispatches only workflows already on the default branch.

For new PVCs the plugin configuration lives in Git under `config:` in
`argocd/apps/hermes-agent/values.yaml` (`secrets.vaultwarden`,
`plugins.enabled`, `plugins.auto_apply`). For the existing prod PVC it is one
documented manual edit of `config.yaml` at cutover: add the same three keys,
keep a backup of the previous file and record the rollback edit. Chart
`bootstrap.overwrite` stays `false`, so each later change to these keys
repeats the manual edit.

On the Hermes Deployment, put every Secret and ConfigMap the rendered
workload reads on the ADR-015 annotations:

- Secrets: `hermes-leader` while the Deployment still reads it,
  `hermes-leader-env`, `hermes-vaultwarden-bootstrap`, and any Secret
  introduced later for the plugin or `bw` delivery.
- ConfigMaps: `hermes-config` and `hermes-leader-config`.

Reloader already watches `platform-apps`. Chart checksums already roll the
pod when `hermes-leader-config` or `hermes-leader-env` change; the
annotations remain required for Terraform and bootstrap objects, which have
no chart checksum.

### Credential check

TCP readiness does not show credentials, so every rollout, cutover step and
DR restore ends with a credential check, and the initContainer's exit status
is checked first: when it failed, the main container has no script. The check
runs as the Hermes user, not root (the image starts as root and drops to
`hermes` through `s6-setuidgid`):

```
kubectl exec -c hermes-agent <pod> -- env HOME=/opt/data \
  /command/s6-setuidgid hermes /opt/hermes/.venv/bin/python /opt/hermes-check/check.py
```

The script aborts unless its effective UID is the `hermes` user, then calls
`discover_plugins()` (plugin secret sources register only then),
`load_hermes_dotenv()`, and prints for each of the four names set or unset and
the source label from `get_secret_source`, never a value. Whether chart values
override `HOME` or `HERMES_HOME` is unknown and is checked on k3d. The
expected result per stage:

| Stage | `API_SERVER_KEY` | Other three |
|---|---|---|
| Control, and rollback | `set / None` | `set / None` |
| Dual-run, and after cutover | `set / vaultwarden` | `set / vaultwarden` |
| Cold start after cutover, Vaultwarden unavailable | `set / None` (generated) | `unset / None` |

`None` does not prove which file supplied a value; the functional requests of
the Test plan prove the running consumers. The check shows what a new process
would load, not what the running process holds. The plugin may reuse its `bw`
session from `runtime_dir`, so a cold login is proven separately in the
rotation drill with an empty ephemeral `runtime_dir`. Stop the rollout, cutover
or DR when a name shows an unexpected state. After Vaultwarden recovers from an
outage, restart the Hermes pod and run the check again. The check is not a
probe: a `startupProbe` runs as a second process that can pass while Hermes's
own fetch failed, and every restart would log in again.

### Order of work

The owner handles production Vaultwarden enablement, including the ADR-041
restore proof of the Vaultwarden database and PVC before that enablement.
Delivery takes two implementation PRs. The first covers Vaultwarden
production readiness under ADR-041 and also adds the artifact image and its
workflow, so the digest exists when the second PR needs it. The second
covers Hermes and starts only
after [PR #17](https://github.com/vymarkov/homelab/pull/17) is merged, ADR-052
is accepted and ESO is cut over in production, the owner has enabled
Vaultwarden, backup and recovery gates have passed, and
k3d has shown unattended `bw` login under the existing Pocket ID SSO policy
(test 0 of the Test plan).

### Cutover

Each phase is one Git revision of the Hermes chart values, applied by Argo
(`hermes-roster` syncs automatically); Terraform changes are separate commits
applied in the stated order. The phase branch or revision is pinned for the
phase, so Argo never applies a later state early. Each phase ends with the
check for its row in the stage table.

1. **Dual-run.** Commit the plugin configuration (`secrets.vaultwarden`,
   `plugins.enabled`, `plugins.auto_apply: false`) and
   `override_existing: true`, with the four names out of
   `secrets.preserve_existing`, and no other source supplying them. On an
   existing PVC, apply the same keys to `config.yaml` by the documented manual
   edit. Check: dual-run row.
2. **Detach.** Commit removal of `secretRef.name=hermes-leader` from
   `extraEnvFrom` only; `configMapRef.name=hermes-config` stays, because it
   carries `TELEGRAM_ALLOWED_USERS`. Remove the PVC `.env` MCP entry and any
   `.env` copies under `/opt/data/backups/config/`. The image generates
   `API_SERVER_KEY` into the PVC `.env`; the owner accepts this, because the
   plugin value replaces it in the process. If a backup copy held the MCP key,
   re-issue it. Restart. Check: after-cutover row, and the MCP control test.
3. **Remove Terraform keys.** Only after the rollback below passed on k3d:
   commit removal of the four keys from the Terraform Secret and module inputs,
   apply Terraform, then Argo syncs the Secret absence.

Between phases, the MCP key in `hermes-leader` must still be valid. A key
re-issued in phase 2 is valid only in Vaultwarden, so the Terraform copy is
retired in phase 3, never kept as a second valid copy.

### Rollback

Rollback reaches a standalone state: the Hermes chart with `hermes-leader`
restored and no bootstrap mount, no initContainer, no plugin and no check
script. The bootstrap Secret and the image must not be needed for Hermes to
start. Before phase 3, rollback is a revert of the phase commits, provided the
`hermes-leader` keys are still valid. After phase 3, or when Vaultwarden is
unavailable after a rotation, re-issue all four keys at their issuers, then:

1. Revert the phase commits in reverse order, so the Argo state returns to
   the standalone target state above. Set `secrets.vaultwarden.enabled: false`
   and remove the plugin from `plugins.enabled` in the same commit.
2. Restore the four keys in the Terraform code and module inputs, apply
   Terraform, then restore the `extraEnvFrom` reference and let Argo sync.
3. Delete the generated `API_SERVER_KEY` line from the PVC `.env`, because
   `.env` wins over the container env, and restore the previous `config.yaml`
   from its backup. Restore the PVC `.env` MCP entry only if the control test
   showed `extraEnvFrom` is not enough.
4. Restart, run the check expecting `set / None` for all four names, and run
   the functional requests.

Two scenarios are rehearsed on k3d: the bootstrap Secret missing (Hermes must
start in the standalone state), and the artifact image unavailable (the same).

### Disaster recovery

During a cluster rebuild, hold the Hermes workload off with
`replicaCount: 0` in `argocd/apps/hermes-agent/values-prod.yaml` (a Git
change, ADR-033; not a live patch) until each of these passes, in order: CNPG
and the Vaultwarden PVC restored from a consistent point (the PVC carries
`rsa_key.pem`), Pocket ID and Tailscale healthy, Vaultwarden up,
`hermes-vaultwarden-bootstrap` delivered, and an item read with the Hermes
account. Then release the hold and run the credential check. The hold keeps
the Application, the Terraform objects and the bootstrap Secret in place and
leaves `hermes_agent_enabled` and the roster flag untouched.
The ADR-041 offline pack covers the Vaultwarden master password.

## Consequences

The plugin allows Hermes to start after a lookup failure, and readiness
stays green. A running pod alone can therefore miss a required credential;
the credential check, not Ready, is the success signal. The image generates
a random `API_SERVER_KEY` when none is supplied, so a failed lookup does not
open the API: it runs with a key nobody knows, and the check reports a
source other than Vaultwarden. The generated key stays in the PVC `.env`
until a rollback removes it.
[Plugin v1.1.3 runtime behavior](https://github.com/cdalvaro/hermes-vaultwarden-secret-source/blob/v1.1.3/README.md#vault-setup-and-runtime-behavior)

Vaultwarden runs one replica with the `Recreate` strategy. A running Hermes
process keeps the values it loaded and survives a Vaultwarden outage. A
Hermes pod that starts during the outage starts without credentials: the
Telegram bot stops answering and model and MCP calls fail until a restart
after Vaultwarden recovers. Disaster recovery follows the hold above.

Vault item edits leave the Kubernetes bootstrap Secret untouched, so Reloader
cannot see them. Cron re-reads sources; other consumers have no proven
refresh, so a vault rotation takes a controlled restart until refresh is
proven per consumer. Changes to the bootstrap Secret use Reloader.

The API key is a standing credential that bypasses 2FA and Pocket ID group
checks. Anyone who can decrypt `hermes-vaultwarden-bootstrap` can unlock the
Hermes account and read its collection. Anyone who can create a workload in
`platform-apps` can mount that Secret. Hermes local commands can read the
mounted bootstrap files, `bw` session state and `.env`. Keep the collection
limited to Hermes credentials. On suspected compromise: revoke collection
access, rotate the API key, reset the account's security stamp (which signs
out its sessions and devices; rotating the API key alone does not), change
the master password, then restore the read-only collection access, write the
four new values into the item, update `hermes-vaultwarden-bootstrap`, replace
the pod, and run a cold start with the positive functional requests. A running
process keeps the old values until replaced. Whether a session opened before
the rotation survives is unknown and is checked in the drill.

## Test plan

Use the reused k3d sandbox with disposable credentials. Record outcomes
without exposing secret values. Follow the
[app testing skill](../../.agents/skills/testing-app-changes/SKILL.md).
Enable Hermes in that sandbox first (`examples/complete` currently sets
`hermes_agent_enabled = false`). Use a disposable Telegram bot and a
sandbox LiteLLM gateway URL. The bootstrap ciphertext for ESO is the dummy
file in `examples/complete/secrets/`; while a test runs, pin
`secrets_repo_branch` to the test revision, and restore it afterwards.

0. Before any Hermes work: a one-off Job in `platform-apps`, with the same
   image and OSS `bw`, proves unattended `bw login --apikey`, unlock and
   read-only collection access under `SSO_ONLY`, using the ESO bootstrap
   Secret. Any failure stops the Hermes PR.
1. Build the artifact image: the PR job builds without pushing; the push to
   `master` publishes `sha-<7>` in the first PR; the Hermes PR pins the
   digest and makes the package public. Check that `mise.lock` carries a
   checksum for the OSS `bw` asset (`bw-oss-linux-*`, not `bw-linux-*`), that
   `bw` runs in the pinned Hermes image (glibc), that the plugin commit equals
   `37c1fd69fb0a1167b93c6a1ea7078b7c86ee3c3a`, and that the image carries the
   GPL licence text and source reference.
2. Render both overlays and the chart: the initContainer and its mounts, the
   check script path and permissions, plugin discovery from
   `/opt/data/plugins/vaultwarden-secret-source`, `plugins.enabled`, the
   bootstrap files under `/run/secrets/hermes-vaultwarden-bootstrap/`,
   ephemeral `bw` state, the `server_url` and `item_ids` of each profile, and
   Reloader annotations for every Secret and ConfigMap named in Decision.
   Change each Terraform and bootstrap object and confirm Reloader, not a chart
   checksum, rolls the pod. Create the Hermes account through Pocket ID SSO.
   From the pod, verify DNS and TLS, unattended API-key login and unlock,
   read-only collection access, that the account cannot write, that no other
   collection is visible, and that the item has exactly the four fields.
3. Run the MCP control test: `extraEnvFrom` only, no PVC `.env` entry, in the
   gateway and the CLI. Then prove the stage table on an empty PVC and on an
   existing PVC taken through phases 1 and 2, with distinguishable legacy test
   values. Exercise an OpenRouter request, Telegram bot operation, authorized
   and unauthorized API calls, a gateway LiteLLM MCP request, and a CLI MCP
   probe, with the PVC `.env` entry removed. Confirm the plugin survives a PVC
   rebuild and a pod restart with GitHub unreachable.
4. After phase 2, confirm the image generated `API_SERVER_KEY` into the PVC
   `.env`, that the plugin value replaced it in the process, and that with
   Vaultwarden down after a restart the API runs with the unknown key and the
   check reports `set / None`.
5. Exercise an unavailable endpoint, rejected bootstrap credentials, one
   missing field, a field set by `preserve_existing`, a failed initContainer
   and a missing artifact. The initContainer status (Pod events and
   conditions) reports image and init errors; the credential check reports
   import and source errors. Confirm a restart after Vaultwarden recovers
   restores all four.
6. Rotate the test vault values: check cron picks them up, then verify the
   other consumers after a controlled restart. Rotate the bootstrap Secret
   separately and verify Reloader starts a pod that passes the credential
   check, with a cold login from an empty ephemeral `runtime_dir`. Run the
   compromise drill: revoke collection access, rotate the API key, reset the
   security stamp, change the master password, restore the read-only access,
   write the new four values, update the bootstrap Secret, replace the pod,
   run a cold start with the positive functional requests, and confirm the
   old values and the old `bw` session are rejected, including on a new
   `bw sync`.
7. Exercise rollback in the documented order, before and after phase 3, and
   after a rotation with Vaultwarden unavailable, and after the MCP key was
   re-issued. Confirm the standalone state starts with the bootstrap Secret
   and the image missing, and that the generated `API_SERVER_KEY` line is
   gone. Run a DR drill with `replicaCount: 0`: restore Vaultwarden, deliver
   the bootstrap Secret, read the item, release the hold, pass the credential
   check and the functional requests. Record sandbox evidence and include the
   implementation rollout plan before merge.
