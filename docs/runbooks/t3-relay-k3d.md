# T3 Connect relay on k3d (ADR-038)

Opt-in, k3d only. Never run any of this against prod or DR. Commands are
from the repo root, through mise, on a tailnet machine that already has
the k3d cluster and the age key `just provision` uses. `<env>` is the
cluster env name, for example `homelab-sandbox-101`.

`*_override.tf` under `examples/complete/` is gitignored. Terraform merges
those files in filename order. A pin in
`argocd_code_revision_override.tf` sorts before `t3_relay_override.tf`, so
the branch pin wins while the relay is on and your own pin wins again
after you delete `t3_relay_override.tf`. Do not add another
`argocd_code_revision` pin that sorts after `t3_relay_override.tf`.

Never edit the worker auth-key line in repo-root `.env`.

## Run the test

The relay must already be on and the image imported (below). Exit 0 means
every required check passed. Evidence (tailnet name replaced by
`<tailnet>`) goes to `artifacts/t3-relay`.

```bash
eval "$(mise exec -- just k3d-env)"
EVIDENCE_DIR=artifacts/t3-relay bash images/t3-relay/smoke.sh
```

Optional environment (same shell, before `smoke.sh`):

- `T3_TEST_EMAIL` — default `t3-smoke@example.com`. A user created for the
  run is deleted on exit, including when a check fails. An existing user
  is kept.
- `T3_E2E=auto` (default) skips the end-to-end check when something is
  missing; `1` fails instead; `0` turns it off.
- `T3_CLI_IMAGE` — fork CLI image for `cli-headless-login`. Unset skips
  that check.

| Check | Pass means |
| --- | --- |
| `health` | `GET <origin>/health` is 200 with `"ok": true` |
| `well-known` | `GET <origin>/.well-known/t3-relay` is JSON naming this Pocket ID issuer and client `t3-code` |
| `oidc-discovery` | Pocket ID reports the exact issuer and a `device_authorization_endpoint` |
| `relay-rejects-junk` | token exchange with a junk token is 401 `invalid_bearer` |
| `pocket-id-user` | the test user is in `t3-relay-users` and has a Pocket ID login (admin one-time access token) |
| `oidc-device-flow` | device flow with PKCE returns an ID token with this `iss` and `aud` |
| `relay-accepts-id-token` | the same exchange with that ID token is 401 `invalid_dpop`: the token was verified, only the junk proof failed |
| `cli-headless-login` | `t3 connect login --headless` prints `Signed in` (SKIP without `T3_CLI_IMAGE`) |
| `env-published` | a host ran `t3 connect link --publish-only`, then `t3 serve --tailscale-serve` with `T3CODE_PUBLIC_URL`; it answers at that URL and reports `linked` / `publish_only` |
| `env-visible-to-second-client` | a second sign-in of the same user lists that environment through the relay with its `manual` endpoint |
| `env-connect` | that client connects through the relay (DPoP), gets a host session, creates and lists a project (orchestration/shell is evidence only) |
| `e2e-environment` | the three above PASS |

### End-to-end check

`smoke.sh` runs this when `T3_E2E` is `auto` or `1`. Same flow by hand:

```bash
t3 connect link --publish-only --headless
T3CODE_PUBLIC_URL=https://<machine>.<tailnet>.ts.net:10443/ \
  t3 serve --tailscale-serve --tailscale-serve-port 10443
```

`t3 connect --publish-only` is a managed link; the check uses
`t3 connect link --publish-only`. The script runs both in `$T3_CLI_IMAGE`
with `--network host`, and mounts this machine's `tailscale` binary and
socket (no new device, no auth key). Needs:

- `T3_CLI_IMAGE`;
- Tailscale operator rights once: `sudo tailscale set --operator=$USER`
  (after `tailscale up`; `serve status` can succeed without it,
  `tailscale serve --https` cannot);
- a free Serve port (`T3_E2E_SERVE_PORT`, default 10443);
- nothing from the relay pod's side: with relay channels (the chart default,
  `RELAY_CHANNELS=true` and `RELAY_MANUAL_ENDPOINTS=off`) the host dials out to
  the relay, so the pod needs no route to this machine and no egress Service.
  The `relay pod -> host URL` line in `e2e-relay-reach.txt` is informational;
  `ENOTFOUND` there is expected. While the relay is on, Terraform also creates
  DNSConfig plus `coredns-custom` forwarding `ts.net` (k3d only); turning the
  relay off removes those. Do not patch the Corefile. Do not `tailscale logout` while testing. Optional last step when
  the experiment is finished: `tailscale logout` only.

At exit the script stops the host and removes a leftover Serve route only
if it points at its own local port. Evidence: `e2e-environments.json`,
`e2e-open-project.json`, `e2e-host-status.json`, `e2e-link.log`,
`e2e-host.log`, `e2e-relay-reach.txt`.

Manual curls (origin from the ConfigMap):

```bash
eval "$(mise exec -- just k3d-env)"
origin=$(kubectl -n t3-relay get cm t3-relay-config -o jsonpath='{.data.RELAY_PUBLIC_ORIGIN}')
issuer=$(kubectl -n t3-relay get cm t3-relay-config -o jsonpath='{.data.OIDC_ISSUER}')
curl -fsS "$origin/health"
curl -fsS "$origin/.well-known/t3-relay"
```

A fork CLI reads the relay from the environment (`--headless` prints a
URL and code; without it, a laptop browser uses
`http://127.0.0.1:34338/callback`):

```bash
T3CODE_RELAY_URL="$origin" T3CODE_OIDC_ISSUER="$issuer" T3CODE_OIDC_CLIENT_ID=t3-code \
  t3 connect login --headless
```

The Pocket ID user must be in group `t3-relay-users`. Desktop and mobile
fork builds: Settings → Connections → T3 Connect service → Self-hosted
relay → `<origin>`.

## Image

Tag is `controllers.relay.containers.relay.image.tag` in
`argocd/apps/t3-relay/values.yaml`, `<branch>-<fork sha>`; the image is
`ghcr.io/vymarkov/homelab/t3-code-relay` with `pullPolicy: IfNotPresent`. CI
(`.github/workflows/build-t3-relay-image.yml`, `workflow_dispatch`) takes
`branch` and `sha` as inputs and builds on the private runner
(`RUNNER_LABEL`); any character that is not valid in a Docker tag in `branch`
becomes `-`.

Publish (once per fork commit), then make the GHCR package public so a cluster
pulls it without a pull secret, and pin tag and digest in `values.yaml`:

```bash
gh workflow run build-t3-relay-image.yml \
  -f branch=t3-self-hosted-connect-service \
  -f sha=9807e81792b15946e5b8c9cf47d3e3f97fde74e4 -f push=true
```

k3d normally pulls the published image (the package must be public). Without
network, or before a new fork commit is published, build it and load it under
the name the chart uses. A digest-pinned `tag` (`<tag>@sha256:…`) never matches a
local build, so for this path run it with the tag-only form of `tag`.

```bash
tag=$(yq '.controllers.relay.containers.relay.image.tag' argocd/apps/t3-relay/values.yaml)
sha=${tag##*-}
src="${XDG_CACHE_HOME:-$HOME/.cache}/t3code-$sha"
if [[ "$(git -C "$src" rev-parse HEAD 2>/dev/null)" != "$sha" ]]; then
  rm -rf "$src"
  git init -q "$src"
  git -C "$src" fetch --depth 1 https://github.com/TuroYT/t3code.git "$sha"
  git -C "$src" checkout FETCH_HEAD
fi
docker build -t "ghcr.io/vymarkov/homelab/t3-code-relay:$tag" -f "$src/infra/relay/selfhost/Dockerfile" "$src"
k3d image import "ghcr.io/vymarkov/homelab/t3-code-relay:$tag" -c "${K3D_CLUSTER_NAME:-homelab-sandbox}"
```

## Turn it on

```bash
git switch feat/adr-038-t3-relay-k3d   # or master once merged
mise exec -- just k3d-status
```

Note the current Argo revision before the first enable (disable restores
it). Write it down; do not commit it:

```bash
terraform -chdir=examples/complete state show -no-color \
  'module.k8s.kubernetes_manifest.argocd_root[0]' \
  | sed -nE 's/^ *targetRevision *= *"(.*)"$/\1/p'
```

`examples/complete/t3_relay_override.tf` (gitignored). `<revision>` is the PR
branch before merge, `HEAD` after. Drop any leftover `t3_relay_egress_fqdn`
line from an older override: Terraform rejects that undeclared variable.

```hcl
variable "t3_relay_enabled" {
  default = true
}

module "k8s" {
  argocd_code_revision = "<revision>"
}
```

The Tailscale Ingress is chart-owned now (`argocd/apps/t3-relay/values.yaml`)
and its host is `t3-relay-<env>` (prod: `t3-relay`); there is no ingress
override file. Enabling the relay also creates the Ingress and requests its
certificate.

```bash
mise exec -- just provision <env>
```

Wait until `app-t3-relay` is `Synced/Healthy`, then run the test above.

While the override is present, every Argo app on this cluster reads
`<revision>`, not only `app-t3-relay`.

## Turn it off (app and Ingress go away)

Delete `examples/complete/t3_relay_override.tf`. If the revision you noted
was not `HEAD` and no other `*_override.tf` pins `argocd_code_revision`,
write `examples/complete/argocd_code_revision_override.tf`:

```hcl
module "k8s" {
  argocd_code_revision = "<saved-revision>"
}
```

```bash
mise exec -- just provision <env>
```

Terraform deletes the namespace, workload, ConfigMap and mint keys (the Pocket
ID client and group are operator CRs and stay; delete them by hand if wanted);
`app-t3-relay` prune removes the chart's objects
(relay, CNPG Cluster, **Tailscale Ingress**), plus the k3d
DNSConfig and `coredns-custom` stub unless `tailscale_dnsconfig_enabled`
stays true. The operator removes its proxy and the Let's Encrypt cert.

The next enable creates a new Ingress, proxy and certificate for
`t3-relay-<env>`. If Let's Encrypt rate-limits that exact name, wait for the
limit window (or use a different `env`); do not force issuance.

## Prod (homelab-infra)

The module creates the Terraform-owned objects (ADR-039). In the module call set
`t3_relay_enabled = true` (and `pocketid_oidc_enabled = true`), then run
`terraform init`: it records the new `hashicorp/tls` requirement in the lock
file. Before that:

- publish the image and make the package public (Image above), and pin the tag
  and digest in `argocd/apps/t3-relay/values.yaml` on the revision prod tracks;
- the prod cluster must resolve `*.ts.net` in-cluster (DNSConfig and the
  CoreDNS stub); the nodes must be `linux/amd64`.

A machine connects by itself (relay channels): on that machine run
`t3 connect link --publish-only --headless` with `T3CODE_RELAY_URL`,
`T3CODE_OIDC_ISSUER` and `T3CODE_OIDC_CLIENT_ID=t3-code` set (see the manual
sign-in above), then `t3 serve`. No Terraform change per machine. The Pocket ID
user must be in group `t3-relay-users`.

The mint key lives in the Terraform state. A new key probably means machines
must re-link.

## Existing state from before ADR-039 (one time)

`examples/complete` has no migration code. If a state already holds the six
objects at the root (`kubernetes_namespace_v1.t3_relay`,
`kubernetes_config_map_v1.t3_relay_config`, `tls_private_key.t3_relay_mint`,
`kubernetes_secret_v1.t3_relay_mint`, and, on a module older than ADR-037,
`pocketid_group.t3_relay_users`, `pocketid_client.t3_relay`), a plain `provision` would destroy the namespace,
the Ingress and its certificate and create new ones. Move them first, from the
root module directory, after a state backup (`terraform state pull`):
`terraform state mv '<address>[0]' 'module.k8s.<address>[0]'` for each, using the
name of your module call in place of `k8s`, and run `terraform plan`: it must
show no change for any `t3_relay` object. Run once on the k3d sandbox
(2026-12-01, ADR-040 verification): six moves, no `replace-provider` needed, the
plan then showed 0 to add and 0 to destroy (only `RELAY_PUBLIC_ORIGIN` changed,
because that state still used a temporary host). Before the moves the same plan
destroyed the namespace and failed on the root-level Pocket ID objects. If the
plan wants to replace anything, stop and restore the backup. Pass the same `env`
as `just provision` (`-var env=<HOSTNAME of the provisioning machine>`): a
different `env` renames every Tailscale host.

## Troubleshooting

- Pod `ErrImageNeverPull`: import the image again (same `K3D_CLUSTER_NAME`).
- Pod `CreateContainerConfigError`: CNPG has not created `t3-relay-db-app`
  yet; `kubectl -n t3-relay get cluster t3-relay-db`.
- Relay restarts at start: migration failed;
  `kubectl -n t3-relay logs deploy/app-t3-relay`.
- Config change: Reloader does not watch `t3-relay`, so
  `kubectl -n t3-relay rollout restart deploy/app-t3-relay`.
- `/health` times out right after enable: the Tailscale Ingress is still
  getting its certificate; the smoke retries for 5 minutes. If Let's Encrypt
  returns too-many-certificates for `t3-relay-<env>`, wait for the limit
  window (or use a different `env`); do not force issuance.
