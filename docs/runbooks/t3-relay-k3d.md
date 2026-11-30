# T3 Connect relay on k3d (ADR-038)

Opt-in, k3d only. Never run any of this against prod or DR. Commands are
from the repo root, inside devbox, on a tailnet machine that already has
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
eval "$(devbox run -- just k3d-env)"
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
- the relay pod able to reach `https://<machine>.<tailnet>.ts.net:<port>`.
  Set `egress.device: "<machine>"` and `rawResources.egress.enabled: true` in
  `argocd/apps/t3-relay/values.yaml` on the revision Argo tracks (the device
  label only; the tailnet domain comes from `global.baseDomain`, which
  Terraform injects) so the chart renders the egress Service. While the
  relay is on, Terraform also creates DNSConfig plus `coredns-custom`
  forwarding `ts.net`; turning the relay off removes those. Do not patch the
  Corefile. Do not `tailscale logout` while testing. Optional last step when
  the experiment is finished: `tailscale logout` only.

At exit the script stops the host and removes a leftover Serve route only
if it points at its own local port. Evidence: `e2e-environments.json`,
`e2e-open-project.json`, `e2e-host-status.json`, `e2e-link.log`,
`e2e-host.log`, `e2e-relay-reach.txt`.

Manual curls (origin from the ConfigMap):

```bash
eval "$(devbox run -- just k3d-env)"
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
`argocd/apps/t3-relay/values.yaml`. `pullPolicy: Never`, so the k3d node
must already have `t3-relay:<sha>`. CI
(`.github/workflows/build-t3-relay-image.yml`, `workflow_dispatch`) takes
`branch` and `sha` as inputs and builds on the private runner
(`RUNNER_LABEL`). Set `push` to publish
`ghcr.io/<owner>/t3-code-relay:<branch>-<sha>`. k3d does not pull it.

```bash
sha=$(yq '.controllers.relay.containers.relay.image.tag' argocd/apps/t3-relay/values.yaml)
src="${XDG_CACHE_HOME:-$HOME/.cache}/t3code-$sha"
if [[ "$(git -C "$src" rev-parse HEAD 2>/dev/null)" != "$sha" ]]; then
  rm -rf "$src"
  git init -q "$src"
  git -C "$src" fetch --depth 1 https://github.com/TuroYT/t3code.git "$sha"
  git -C "$src" checkout FETCH_HEAD
fi
docker build -t "t3-relay:$sha" -f "$src/infra/relay/selfhost/Dockerfile" "$src"
k3d image import "t3-relay:$sha" -c "${K3D_CLUSTER_NAME:-homelab-sandbox}"
```

## Turn it on

```bash
git switch feat/adr-038-t3-relay-k3d   # or master once merged
devbox run -- just k3d-status
```

Note the current Argo revision before the first enable (disable restores
it). Write it down; do not commit it:

```bash
terraform -chdir=examples/complete state show -no-color \
  'module.k8s.kubernetes_manifest.argocd_root[0]' \
  | sed -nE 's/^ *targetRevision *= *"(.*)"$/\1/p'
```

`examples/complete/t3_relay_override.tf` (gitignored). The egress Service is
chart-owned, so it needs no Terraform variable: enable it in
`argocd/apps/t3-relay/values.yaml` on `<revision>` only when you run the
end-to-end check. Drop any leftover `t3_relay_egress_fqdn` line from an older
override — Terraform now rejects that undeclared variable, and the Service it
used to create is destroyed on the next apply (Argo recreates it from the
chart). `<revision>` is the PR branch before merge, `HEAD` after.

```hcl
variable "t3_relay_enabled" {
  default = true
}

module "k8s" {
  argocd_code_revision = "<revision>"
}
```

`examples/complete/t3_relay_ingress_override.tf` (gitignored). Leave this
file in place when you turn the relay off, so the Tailscale Ingress and
its certificate stay. Omit `t3_relay_ingress_hostname` to use
`t3-relay-<env>`. Use a new label if Let's Encrypt has rate-limited a
prior name.

```hcl
variable "t3_relay_ingress_enabled" {
  default = true
}

variable "t3_relay_ingress_hostname" {
  default = "t3-relay-k3d2"
}
```

```bash
devbox run -- just provision <env>
```

Wait until `app-t3-relay` is `Synced/Healthy`, then run the test above.

While the override is present, every Argo app on this cluster reads
`<revision>`, not only `app-t3-relay`.

## Turn it off (cluster and Ingress stay)

Delete `examples/complete/t3_relay_override.tf` only. Keep
`t3_relay_ingress_override.tf`. If the revision you noted was not `HEAD`
and no other `*_override.tf` pins `argocd_code_revision`, write
`examples/complete/argocd_code_revision_override.tf`:

```hcl
module "k8s" {
  argocd_code_revision = "<saved-revision>"
}
```

```bash
devbox run -- just provision <env>
```

Terraform deletes the workload and the Pocket ID client and group, and
`app-t3-relay` prune removes the chart's objects (relay, CNPG Cluster,
egress Service), plus the k3d DNSConfig and `coredns-custom` stub unless
`tailscale_dnsconfig_enabled` stays true. Namespace `t3-relay`, the
Tailscale Ingress, and the operator proxy/cert stay.

To also drop the Ingress (next enable creates a new MagicDNS device and
cert): delete `t3_relay_ingress_override.tf` as well, then
`just provision <env>`. Do not do that as part of a normal turn-off. Do
not force certificate issuance.

## Troubleshooting

- Pod `ErrImageNeverPull`: import the image again (same `K3D_CLUSTER_NAME`).
- Pod `CreateContainerConfigError`: CNPG has not created `t3-relay-db-app`
  yet; `kubectl -n t3-relay get cluster t3-relay-db`.
- Relay restarts at start: migration failed;
  `kubectl -n t3-relay logs deploy/app-t3-relay`.
- Config change: Reloader does not watch `t3-relay`, so
  `kubectl -n t3-relay rollout restart deploy/app-t3-relay`.
- `/health` times out right after enable: the Tailscale Ingress is still
  getting its certificate; the smoke retries for 5 minutes. If Let's
  Encrypt returns too-many-certificates for that exact name, set a new
  `t3_relay_ingress_hostname` (do not delete the old tailnet device).
