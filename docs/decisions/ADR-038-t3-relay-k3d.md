# ADR-038: T3 Connect relay on k3d (fork build, opt-in)

- Status: Proposed. Partly superseded by [ADR-039](ADR-039-t3-relay-main-module.md): channels on, no operator egress, Terraform in the main module.
- Date: 2026-11-29
- Deciders: owner
- Related:
  - Upstream: [pingdotgg/t3code#34302](https://github.com/pingdotgg/t3code/pull/34302) "feat(connect): run your own T3 Connect relay with OIDC sign-in", fork `TuroYT/t3code` branch `t3/self-hosted-connect-service` at `9807e81792b15946e5b8c9cf47d3e3f97fde74e4`
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (day-2 apps are Argo), [ADR-005](ADR-005-sops-in-cluster.md) (secrets), [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID), [ADR-015](ADR-015-stakater-reloader.md) (Reloader), [ADR-023](ADR-023-mailpit-k3d.md) (k3d-only Terraform in `examples/complete/`), [ADR-026](ADR-026-verdaccio-npm-registry.md) (`features.yaml` overlays), [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (Git over scripts), [ADR-035](ADR-035-argo-cluster-parameters.md) (cluster parameters)
  - ADR-037 is reserved by open PR #127 (pocket-id-operator, not merged); this record is **038** and uses the merged Terraform client mechanism.
  - Runbook: [docs/runbooks/t3-relay-k3d.md](../runbooks/t3-relay-k3d.md)
  - k3d evidence: branch `test/t3-relay-k3d-evidence` (never merged)

## Owner decisions (2026-11-30)

- `t3_relay_enabled` in `examples/complete` (default false): approved.
- ADR-005 exception: Terraform `tls` mint-key Secret, **k3d only**:
  approved. Prod must use a SopsSecret.
- Ingress stays Tailscale. Channels stay off.
- Test evidence lives on the never-merged branch `test/t3-relay-k3d-evidence`.
- Owner decision (option 1): the relay pod reaches tailnet-hosted
  environments through **native Tailscale operator egress** (`ExternalName`
  Service + `tailscale.com/tailnet-fqdn`) and in-cluster MagicDNS
  (`DNSConfig` + k3s `coredns-custom` `ts.net` stub). Prod needs the same
  egress path (not implemented in `terraform/` in this change). On k3d the
  e2e smoke creates and removes the egress Service itself, so no host name
  is committed.
- Owner decision (2026-11-30): the Tailscale Ingress is **chart-owned**
  (`argocd/apps/t3-relay/values.yaml`) and is created/pruned with
  `app-t3-relay`. Hostname is `t3-relay<ts_suffix>` (the same formula as the
  other Tailscale apps); `t3_relay_ingress_enabled`,
  `t3_relay_ingress_hostname` and the gitignored
  `t3_relay_ingress_override.tf` are gone. This supersedes the earlier
  "Ingress survives disable" decision: turning the relay off now removes the
  Ingress, operator proxy and cert, and the next enable requests a new cert.
- Still required on the worker: after `tailscale up`,
  `sudo tailscale set --operator=node`. The worker auth-key line in
  repo-root `.env` is read-only: never delete or rewrite it. Optional last
  step is `tailscale logout` only.

## Context

The owner wants to try the self-hosted T3 Connect relay from an unmerged
upstream PR on a local k3d cluster before deciding anything for prod. The
relay is the control plane that links T3 Code clients (desktop, mobile, CLI)
to their environments. Facts below were read from the fork at the pinned
commit:

- Build: `infra/relay/selfhost/Dockerfile`, context = repo root. No published
  image. Node 26, `node src/node.mjs`, user `node` (uid 1000), port 8080.
- `GET /health` runs `SELECT 1` and returns `{"ok":true,"service":"relay"}`.
  `GET /.well-known/t3-relay` returns `{"oidc":{"issuer","clientId"},"managedTunnels"}`.
- Postgres (compose uses `postgres:16-alpine`) via `DATABASE_URL`; drizzle
  migrations run at start and the process exits if one fails.
- Env: `RELAY_PUBLIC_ORIGIN` (required), `OIDC_ISSUER` + `OIDC_AUDIENCE`
  (issuer compared exactly; audience is the client id; the app sends the
  provider's ID token), `CLOUD_MINT_PRIVATE_KEY_FILE` /
  `CLOUD_MINT_PUBLIC_KEY_FILE` (Ed25519, PKCS#8 / SPKI PEM, from
  `gen-keys.sh`), optional `RELAY_CHANNELS` (default false),
  `RELAY_MANUAL_ENDPOINTS` (default `off` in code, `public` in compose;
  `private` also allows tailnet addresses), `APNS_ENABLED=false`.
- Queues, rate limits and channels are in memory: one replica.
- With channels on, the relay checks carried environments through its own
  `RELAY_PUBLIC_ORIGIN`, so the pod must reach that URL.
- Clients: desktop `t3code://app/oidc/callback`, mobile `t3code://oidc`, CLI
  loopback `http://127.0.0.1:34338/callback` or the device flow
  (`t3 connect login --headless`). Pocket ID v2.15.0 (this lab) advertises
  `device_authorization_endpoint`.

Stock T3 Code builds cannot use a self-hosted relay; the owner builds the
apps from the fork branch later. Nothing here touches prod or DR.

## Options

1. **Opt-in Argo app on k3d, fork image built locally (chosen).**
2. Docker Compose from the fork on the worker. Fastest, but tests nothing
   about this repo (Argo, Tailscale Ingress, Pocket ID, CNPG).
3. Wait for an upstream image and enable it in `features.k3d.yaml` for every
   k3d cluster. Blocked: there is no image, and an everywhere-on app with
   `pullPolicy: Never` fails on clusters that did not import it.

## Decision

1. **Argo app `app-t3-relay`** (bjw-s `app-template` 4.6.2, same as Atuin /
   OneTimeSecret) in its own namespace `t3-relay`, wave 10, row in
   `argocd/config/features.yaml` with `enabled: "false"` and **no profile
   overlay** turning it on. One replica, `Recreate`.
2. **Opt-in per cluster, not per profile.** New module input
   `argocd_app_enable_overrides` (set of app names, default empty) appends a
   list generator to the `homelab` ApplicationSet merge that sets
   `enabled: "true"` by name. `examples/complete` sets it to
   `["app-t3-relay"]` only when its new `t3_relay_enabled` variable (default
   **false**) is true. Prod and DR never set it, so their plans do not change.
   This is the exception the "examples/complete enables apps by default" rule
   allows for an app the ADR marks opt-in.
3. **Turning it on** is a gitignored Terraform override file
   (`examples/complete/t3_relay_override.tf`, native `*_override.tf` merge)
   written by hand (see the runbook), then `just provision <env>`. The same
   file sets `argocd_code_revision` to the PR branch so Argo reads unmerged
   manifests (the "testing an unmerged branch" case in ADR-033). Terraform
   applies override files in filename order, so an operator pin in
   `argocd_code_revision_override.tf` loses while t3-relay is on and wins
   again after `t3_relay_override.tf` is removed. Note the applied revision
   before the first enable; on turn-off, write it back as that pin only when
   no pin file exists (the case where the value lived only in state). Do not
   add a pin file that sorts after `t3_relay_override.tf`.
4. **Terraform in `examples/complete/t3-relay.tf` only** (k3d-only, like
   Mailpit in ADR-023; never in `terraform/`), all gated on
   `t3_relay_enabled`:
   - namespace `t3-relay` (Terraform writes into it before Argo syncs;
     Argo `createNamespace: "false"`);
   - ConfigMap `t3-relay-config`: `RELAY_PUBLIC_ORIGIN`
     (`https://t3-relay<ts_suffix>.<tailnet>.ts.net`), `OIDC_ISSUER` (Pocket ID
     `APP_URL`), `OIDC_AUDIENCE` (`t3-code`);
   - Secret `t3-relay-mint` from `tls_private_key` (ED25519): keys
     `cloud-mint-private.pem` / `cloud-mint-public.pem`, mounted read-only
     at `/run/secrets/t3-relay` (mode 0440, fsGroup 1000);
   - Operator **egress Service** `t3-relay-egress` (`type: ExternalName`,
     `externalName: placeholder`, annotation `tailscale.com/tailnet-fqdn`)
     is **not in Git** (neither chart nor Terraform). `smoke.sh` creates it
     for the machine it runs on, from that machine's own MagicDNS name read
     from `tailscale status`, when it starts the e2e host, and deletes it at
     exit (an existing Service of that name is used and kept). A chart or
     Terraform Service would need the host label committed on the revision
     Argo tracks (or a new `examples/` variable), and the target only exists
     while a test host runs. Ports 443 and 10443 (HTTPS / Serve). Operator
     chart/image **v1.104.7** documents these fields (standalone egress; no
     ProxyGroup). The operator rewrites `spec.externalName`; Argo does not
     manage the Service, so no `ignoreDifferences` is needed.
   - **DNSConfig** `ts-dns` (existing module resource) and k3s
     `kube-system/coredns-custom` (`ts.server` forward to the nameserver
     ClusterIP `10.43.0.20`) while `t3_relay_enabled` is true, so `*.ts.net`
     for that egress target (and Tailscale Ingresses) resolve in-cluster.
     Disable restores CoreDNS to the prior stub-less ConfigMap. DNSConfig is
     a singleton; this reuses the module CR rather than a second one.
   - Pocket ID group `t3-relay-users` and **public** client `t3-code`
     (`is_public = true`, `pkce_enabled = true`, no secret), callbacks
     `t3code://app/oidc/callback`, `http://127.0.0.1:34338/callback`,
     `t3code://oidc`, `allowed_user_groups = [t3-relay-users]`. Gated on
     `pocketid_oidc_enabled && t3_relay_enabled` (issue #109 rule), ordered
     after `module.k8s` (seed group, ADR-006 401 race).
5. **Database: a dedicated one-instance CNPG `Cluster` `t3-relay-db`**
   (Postgres 16.15, 1Gi `local-path`, `initdb` database/owner `relay`) as an
   app-template `rawResource` in the same Argo app. CNPG generates Secret
   `t3-relay-db-app`; the relay reads its `uri` key as `DATABASE_URL`. The
   shared cluster is not used because a new managed role there would change
   prod's `cnpg-cluster` values. No backups (throwaway k3d data).
6. **Ingress:** chart-owned `ingress.main` in
   `argocd/apps/t3-relay/values.yaml` (not Terraform):
   `forceRename: t3-relay`, `className: tailscale`, host
   `t3-relay{{ .Values.global.tsSuffix }}`, `defaultBackend` to
   `app-t3-relay:8080`, TLS host from the same tpl, and annotation
   `tailscale.com/experimental-forward-cluster-traffic-via-ingress`. No
   Homepage tile. `RELAY_PUBLIC_ORIGIN` uses the same label. The Ingress is
   pruned with the app, so turning the relay off also removes the operator
   proxy and cert; enabling again mints a new one.
7. **Relay env in Git:** `RELAY_MANUAL_ENDPOINTS=private`,
   `RELAY_CHANNELS=false`, `APNS_ENABLED=false`. Probes: startup and
   readiness `GET /health`, liveness TCP 8080 (a database blip should not
   restart the relay).
8. **Image:** `t3-relay:<fork commit>` with `pullPolicy: Never` on k3d.
   The tag in `argocd/apps/t3-relay/values.yaml` is the single pin. The
   runbook fetches that commit, runs `docker build` with the fork's
   Dockerfile, and `k3d image import`s it. CI
   (`.github/workflows/build-t3-relay-image.yml`) is `workflow_dispatch`
   with inputs `branch` and `sha` (it does not read this file). It builds
   on `vars.RUNNER_LABEL` and, when `push` is true, publishes
   `ghcr.io/<owner>/t3-code-relay:<branch>-<sha>`. The cluster does
   not pull that package.
9. **Reloader:** annotations name `t3-relay-config`, `t3-relay-mint`,
   `t3-relay-db-app`, but namespace `t3-relay` is not in Reloader's list, so
   they are inert. Out of scope on purpose: none of these values change after
   creation on k3d; a change means `kubectl -n t3-relay rollout restart
   deploy/app-t3-relay` (runbook). Adding the namespace to Reloader would
   break `platform-reloader` sync on clusters without it.
10. **Smoke** (`images/t3-relay/smoke.sh`; runbook): `/health`
    200, `/.well-known/t3-relay` names this issuer and client, Pocket ID
    discovery issuer exact and device flow present, the relay refuses a junk
    token (`invalid_bearer`), a headless device-flow ID token for a dedicated
    test user `t3-smoke@example.com` (created through the Pocket ID admin API,
    deleted on exit, also on failure), the relay accepts that token (fails only at the junk DPoP proof,
    `invalid_dpop`), and optionally `t3 connect login --headless` from a
    fork-built CLI image. Check 9 (end to end, owner-approved scope): a
    publish-only host (`t3 connect link --publish-only`, then `t3 serve
    --tailscale-serve` with `T3CODE_PUBLIC_URL`) on the worker's own
    tailscaled, and a second sign-in of the same user listing it through
    the relay, connecting with DPoP and opening a project
    (`images/t3-relay/e2e-client.mjs`). Relay stays
    `RELAY_MANUAL_ENDPOINTS=private`, channels off.

### Native features vs glue

| Piece | Native | Glue |
| --- | --- | --- |
| Opt-in toggle | Argo merge generator + Terraform `*_override.tf` | one HCL list in `terraform/argocd.tf` |
| Mint keys | `tls_private_key` + `kubernetes_secret_v1` | none |
| DB + credentials | CNPG `Cluster` + its generated `-app` Secret | none |
| OIDC client | `trozz/pocketid` (existing provider) | none |
| Image | `git fetch` + `docker build` + `k3d image import` | runbook for k3d; GHCR publish on master |
| Smoke login | Pocket ID device flow + admin one-time access token API | `smoke.sh` (curl + python3) |
| E2E check | `t3 connect link` / `t3 serve --tailscale-serve`, relay + host HTTP APIs, WebCrypto DPoP | `smoke.sh` check 9 + `e2e-client.mjs` |
| Relay → tailnet host | operator egress Service (`tailnet-fqdn`, created and removed by `smoke.sh`) + DNSConfig nameserver | k3s `coredns-custom` `ts.net` stub (k3d only) |
| Tailscale Ingress | app-template `ingress` + operator proxy/cert | none (app enable/disable owns it) |

## Consequences

- Prod and DR: no change. The module gains one input with an empty default;
  `examples/complete` gains `t3_relay_enabled` (default false).
- **ADR-005 exception (k3d only, owner decision 2026-11-30):** `t3-relay-mint`
  is a Terraform-seeded Secret whose private key sits in the local k3d state.
  Prod must use a SopsSecret.
- The relay trusts only `RELAY_PUBLIC_ORIGIN` and ignores `X-Forwarded-*`,
  so the Tailscale Ingress needs no header config.
- OIDC: the pod fetches Pocket ID discovery/JWKS at the MagicDNS issuer
  lazily (first token), the same path OneTimeSecret's oauth2-proxy uses on
  k3d. A wrong issuer string shows up as a token refusal, not a crash.
- Channels stay off (owner decision): turning them on needs the pod to reach
  its own tailnet origin, which has not been checked on k3d.
- The smoke uses the static API key (k3d only) to create its test user, set
  the members of `t3-relay-users` (dedicated group) and mint a one-time
  access token. An existing `T3_TEST_EMAIL` user is used and kept.
- With channels off, the relay calls a publish-only host's own URL on every
  connect, so the relay pod must reach the host's tailnet URL. k3d does that
  with operator egress + DNSConfig (owner decision, option 1; the smoke
  creates the egress Service); without it,
  CoreDNS/host DNS yields the CGNAT address and the connect mint gets
  `ECONNREFUSED`. The e2e check uses the worker's tailscaled and a non-443
  Serve port, creates no Tailscale device, and removes only its own Serve
  route. Prod must provide the same egress path to tailnet-hosted
  environments.
- A different fork commit means a new tag in `values.yaml`, a local
  image rebuild (runbook) plus the CI image for that pin, and a resync.
- While the override sets `argocd_code_revision` to the PR branch, every
  Argo app on that cluster reads the branch, not only `app-t3-relay`. The
  branch is master plus this change, so the rest should not move; disable
  puts the previous revision back.
- Smoke evidence replaces the tailnet name with `<tailnet>` before it is
  saved, since it may be committed (ADR-034).
- Turning it off (delete `t3_relay_override.tf`, then `just provision`)
  deletes the Terraform-owned objects (namespace, ConfigMap, mint keys,
  Pocket ID client/group), prunes the chart objects via `app-t3-relay`
  (relay, database, **Tailscale Ingress** → operator proxy
  and cert), and removes the k3d DNSConfig stub. The image stays in the k3d
  nodes. The next enable creates a new Ingress/proxy and requests a new
  Let's Encrypt cert for the same name.

## Test plan

Owner-run (or worker-run) on k3d, per the runbook: import the image, write
the gitignored override, `just provision <env>`, `bash
images/t3-relay/smoke.sh` with every required check PASS, then delete
`t3_relay_override.tf` and provision again (the app, Ingress, proxy and
cert are removed) so the root app is back on its previous revision.
Evidence on
`test/t3-relay-k3d-evidence` without tokens, codes, keys or the tailnet name.
