# T3 Connect relay on k3d (ADR-038)

Opt-in, k3d only. Never run any of this against prod or DR. Run every
command from the repo root inside devbox on a tailnet machine that has the
k3d cluster and the age key that `just provision` already uses. `<env>` is
the cluster's env name, for example `homelab-sandbox-101`.

Environment variables must go through `env` inside devbox:
`devbox run -- env VAR=value just <recipe>`. A bare `VAR=value devbox run --
just …` does not reach the recipe. `K3D_CLUSTER_NAME` defaults to
`homelab-sandbox`.

When you pipe a recipe into `tee`, run `set -o pipefail` first, so a failing
recipe is not hidden behind `tee`'s exit code 0.

## Turn it on

```bash
set -o pipefail
git switch feat/adr-038-t3-relay-k3d   # or master once merged
devbox run -- just k3d-status

# 1. Image: fetch the fork commit pinned in argocd/apps/t3-relay/values.yaml,
#    docker build, k3d image import. A re-run skips the build.
devbox run -- env K3D_CLUSTER_NAME=homelab-sandbox just t3-relay-image

# 2. Enable: writes the gitignored examples/complete/t3_relay_override.tf,
#    runs just provision <env>, waits for app-t3-relay Synced/Healthy.
#    Second argument = git ref Argo reads: the PR branch before merge,
#    omit it (HEAD) after merge.
# After tailscale up (once per worker login, not per disable):
#   sudo tailscale set --operator=node
# Optional: operator egress to this machine's MagicDNS name (T3_E2E=1).
# Optional: T3_RELAY_INGRESS_HOSTNAME (MagicDNS label). Empty = t3-relay-<env>.
# Use a new label if Let's Encrypt has rate-limited a prior name.
devbox run -- env T3_RELAY_EGRESS_FQDN=<machine>.<tailnet>.ts.net \
  T3_RELAY_INGRESS_HOSTNAME=t3-relay-k3d2 \
  just t3-relay-k3d-enable <env> feat/adr-038-t3-relay-k3d
```

Re-running step 2 is safe (same file, same apply, saved revision kept).

Argo revision while it is on: the override sets `argocd_code_revision` for
the whole cluster. The first enable prints `saved current
argocd_code_revision: <value>` (read from Terraform state into the gitignored
`examples/complete/.t3-relay-prev-revision`). Your own pin in
`examples/complete/argocd_code_revision_override.tf` stays untouched. It
sorts before `t3_relay_override.tf`, so the branch wins while t3-relay is on
and your pin wins again after disable. Enable stops if another file that
sorts after it pins the revision.

## Check it

```bash
devbox run -- just t3-relay-cli-image    # optional: fork CLI image t3-cli:<commit> (slow first build)
devbox run -- just t3-relay-smoke        # exit 0 = all required checks pass
# options: devbox run -- env EVIDENCE_DIR=artifacts/t3-relay T3_TEST_EMAIL=t3-smoke@example.com T3_E2E=1 just t3-relay-smoke
```

Defaults: the smoke creates the Pocket ID user `t3-smoke@example.com`, adds
it to `t3-relay-users`, and deletes it on exit, also when a check fails. If
`T3_TEST_EMAIL` names an existing user, that user is used and kept. The CLI
check uses `t3-cli:<commit>` when that image exists locally. Otherwise it
prints `cli-headless-login will SKIP: …`. Set `T3_CLI_IMAGE` to force or
(empty) to skip. Evidence goes to `artifacts/t3-relay`, with the tailnet
name replaced by `<tailnet>`.

| Check | Pass means |
| --- | --- |
| `health` | `GET <origin>/health` is 200 with `"ok": true` |
| `well-known` | `GET <origin>/.well-known/t3-relay` is JSON naming this Pocket ID issuer and client `t3-code` |
| `oidc-discovery` | Pocket ID reports the exact issuer and a `device_authorization_endpoint` |
| `relay-rejects-junk` | token exchange with a junk token is 401 `invalid_bearer` |
| `pocket-id-user` | the test user is in `t3-relay-users` and has a Pocket ID login (admin one-time access token) |
| `oidc-device-flow` | device flow with PKCE returns an ID token with this `iss` and `aud` |
| `relay-accepts-id-token` | the same exchange with that ID token is 401 `invalid_dpop`: the token was verified, only the junk proof failed |
| `cli-headless-login` | `t3 connect login --headless` prints `Signed in` (SKIP without a CLI image) |
| `env-published` | a host (CLI image) ran `t3 connect link --publish-only`, then `t3 serve --tailscale-serve` with `T3CODE_PUBLIC_URL`; it answers at that URL and reports `linked` / `publish_only` |
| `env-visible-to-second-client` | a second sign-in of the same user lists that environment through the relay with its `manual` endpoint |
| `env-connect` | that client connects through the relay (DPoP), gets a host session, creates and lists a project (orchestration/shell is evidence only) |
| `e2e-environment` | the three above PASS |

### End-to-end environment check (check 9)

This runs on the machine where you run the smoke. The flow in T3 Code terms:

```bash
t3 connect link --publish-only --headless      # not `t3 connect --publish-only`: that is a managed link
T3CODE_PUBLIC_URL=https://<machine>.<tailnet>.ts.net:10443/ \
  t3 serve --tailscale-serve --tailscale-serve-port 10443   # foreground; the link is made at start
```

The smoke runs both in the `t3-cli` image with `--network host`. It
reuses this machine's tailscaled: it mounts the host `tailscale` binary and
the socket, so it creates no new Tailscale device and needs no auth key.
Needs:

- a CLI image (`just t3-relay-cli-image`);
- Tailscale operator rights for your user (one time:
  `sudo tailscale set --operator=$USER`);
- a free Serve port (`T3_E2E_SERVE_PORT`, default 10443; your existing
  Serve routes are never touched);
- the relay pod able to reach `https://<machine>.<tailnet>.ts.net:<port>`.
  The relay calls the host on connect; see `e2e-relay-reach.txt`. Enable
  with `T3_RELAY_EGRESS_FQDN` set to that MagicDNS name so Terraform
  creates the operator egress Service and (while t3-relay is on) DNSConfig
  + `coredns-custom` forwarding `ts.net` to the nameserver. Disable removes
  those; CoreDNS is left as before. Do not patch the Corefile. After
  `tailscale up`, `sudo tailscale set --operator=node` (`serve status`
  can succeed without it; `tailscale serve --https` cannot). Do not
  `tailscale logout` on disable. Never delete or rewrite the worker
  auth-key line in repo-root `.env` (read-only). If this k3d experiment
  is finished, optional last step is `tailscale logout` only.

`T3_E2E=auto` (default) skips when something is missing, `T3_E2E=1` fails
instead, and `T3_E2E=0` turns the check off. At exit the smoke stops the
host, which removes its Serve route; it removes a leftover route only if
that route points at its own local port. The relay keeps the link row until
disable drops the namespace. Evidence: `e2e-environments.json` (second
client's list), `e2e-open-project.json`, `e2e-host-status.json`,
`e2e-link.log`, `e2e-host.log` (filtered, URLs redacted) and
`e2e-relay-reach.txt`.

Manual equivalents (origin from the ConfigMap):

```bash
eval "$(devbox run -- just k3d-env)"
origin=$(kubectl -n t3-relay get cm t3-relay-config -o jsonpath='{.data.RELAY_PUBLIC_ORIGIN}')
issuer=$(kubectl -n t3-relay get cm t3-relay-config -o jsonpath='{.data.OIDC_ISSUER}')
curl -fsS "$origin/health"                   # {"ok":true,"service":"relay"}
curl -fsS "$origin/.well-known/t3-relay"     # {"oidc":{"issuer":"…","clientId":"t3-code"},"managedTunnels":false}
```

CLI sign-in from a fork build (fork `infra/relay/selfhost/README.md`): the
CLI reads the relay from the environment. On a laptop with a browser drop
`--headless` and it uses the `http://127.0.0.1:34338/callback` loopback;
`--headless` prints a URL and code for Pocket ID's device page.

```bash
T3CODE_RELAY_URL="$origin" T3CODE_OIDC_ISSUER="$issuer" T3CODE_OIDC_CLIENT_ID=t3-code \
  t3 connect login --headless
# no local build: docker run --rm -it --network host -e HOME=/tmp \
#   -e T3CODE_RELAY_URL="$origin" -e T3CODE_OIDC_ISSUER="$issuer" -e T3CODE_OIDC_CLIENT_ID=t3-code \
#   t3-cli:<commit> connect login --headless
```

Your Pocket ID user must be in group `t3-relay-users` (add it in the Pocket
ID admin UI).

Desktop / mobile apps: Settings → Connections → T3 Connect service →
Self-hosted relay → `<origin>` (fork builds only).

## Turn it off (cluster stays)

```bash
devbox run -- just t3-relay-k3d-disable <env>
```

Removes `t3_relay_override.tf` and provisions. Terraform deletes the
workload (relay, database, keys, egress Service), the Pocket ID client and
group, and the k3d DNSConfig + `coredns-custom` stub unless
`tailscale_dnsconfig_enabled` stays true. Namespace `t3-relay`, the
Tailscale Ingress, and the operator proxy/cert **stay**
(`t3_relay_ingress_override.tf`). Argo goes back to the revision
from before enable:

- a pin in another `*_override.tf` stays and wins (`argocd_code_revision
  stays as pinned in: …`);
- otherwise, if the saved value is not `HEAD`, disable writes it to
  `argocd_code_revision_override.tf` (`restored argocd_code_revision = …`);
- the saved file is removed after a successful provision.

Optional: `docker image rm t3-relay:<commit> t3-cli:<commit>`. Never
`just destroy` / `just k3d-down` for this. To also delete the Ingress
(new MagicDNS device and a new cert on next enable):

```bash
devbox run -- just t3-relay-k3d-purge <env>
```

Do not run purge from disable. Do not force certificate issuance.

## Troubleshooting

- Pod `ErrImageNeverPull`: run `just t3-relay-image` (same `K3D_CLUSTER_NAME`).
- Pod `CreateContainerConfigError`: CNPG has not created `t3-relay-db-app`
  yet; `kubectl -n t3-relay get cluster t3-relay-db`.
- Relay restarts at start: migration failed; `kubectl -n t3-relay logs deploy/app-t3-relay`.
- Config change: Reloader does not watch `t3-relay`, so
  `kubectl -n t3-relay rollout restart deploy/app-t3-relay`.
- `/health` times out right after enable: the Tailscale Ingress is still
  getting its certificate; the smoke retries for 5 minutes. If Let's
  Encrypt returns too-many-certificates for that exact name, set a new
  `T3_RELAY_INGRESS_HOSTNAME` (do not delete the old tailnet device).
- Disable failed half-way: `examples/complete/.t3-relay-prev-revision` is
  kept; fix the cause and re-run disable.
