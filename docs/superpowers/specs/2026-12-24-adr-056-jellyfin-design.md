# ADR-056 implementation — design

Date: 2026-12-24. Status: **standing go to implement (owner's scheduled
automation prompt); ADR-056 is Accepted (owner, 2026-12-24)**. The go covers
one PR and a k3d sandbox proof only: no merge, no production change.
Implements [ADR-056](../../decisions/ADR-056-jellyfin.md) decisions 1–10 and
Test plan T1–T8. T9 (real NFS) is consumer-side.
Plan: [2026-12-24-adr-056-jellyfin.md](../plans/2026-12-24-adr-056-jellyfin.md).
Branch: `t3/adr-056-jellyfin-impl`.

## Intent

Run Jellyfin 12.4 in namespace `jellyfin` through Argo CD, reachable on the
tailnet, with a read-only media library and Pocket ID login through the K0lin
SSO plugin. The k3d profile runs it with two generated sample films; prod
stays off.

## Goals

- Argo row `app-jellyfin` (`app-template` 4.6.2, wave 10), off in the base and
  on in `features.k3d.yaml`.
- The Pocket ID group and client CRs in `argocd/apps/jellyfin/values.yaml`.
- An init container that installs the pinned plugin and renders its XML.
- Terraform namespace, Tailscale Ingress and Homepage tile.
- `scripts/check-jellyfin.sh`, which runs the real init script offline.
- Sandbox proof of T1–T8, and `docs/rollouts/ADR-056-jellyfin.md`.

## Non-goals

- Production cutover, `features.prod.yaml`, `homelab-infra`, a real NFS mount.
- Backup, GPU transcoding, role mapping, non-root (later amendments).
- Any change to `helm/charts/pocket-id-clients` or `local.pocketid_clients`.
- Changing ADR-056 text or status.

## Fixed by the ADR (not reopened here)

| Decision | Value |
| --- | --- |
| Chart, image | `app-template` 4.6.2; `docker.io/jellyfin/jellyfin:12.4` by digest; init `python:3.13-slim` by digest |
| Names | row, Deployment, Service and PVC `app-jellyfin`; namespace `jellyfin`; group `jellyfin-users`; client `jellyfin`; Secret `jellyfin-oidc`; plugin provider `pocket-id` |
| Workload | one replica, `Recreate`, no ServiceAccount token, root, CPU transcoding only |
| Row flags | `createNamespace: "false"`, `pocketIdClient: "true"`, `waitForCrds: "true"`, `wave: "10"`, no `homepage` block |
| Namespace | Terraform, gated on `var.argocd_enabled`, not `jellyfin_enabled` |
| Media | `type: nfs`, `server` and `path` empty in this repo, mounted read-only |
| SSO | `EnableAuthorization` off, `PreserveAdminPermissions` on, `SchemeOverride` `https`, local administrator `jf-admin` |

## Facts checked 2026-12-24 that change how

Sources: `app-template` 4.6.2 renders, plugin source at `v5.1.1`, Jellyfin at
`v12.4`, Pocket ID at `v3.3.0`, and a throwaway local `docker run` of the two
pinned images with dummy credentials (no cluster, no sandbox).

| # | ADR text | Found | Resolution |
| --- | --- | --- | --- |
| R1 | T4: a Pocket ID user named `jf-admin` does not take over the local administrator | **It does.** With no saved link, `CreateCanonicalLinkAndUserIfNotExist` calls `GetUserByName(preferred_username)` (case-insensitive), links that account and signs in as it. `EnableAuthorization` off does not prevent it. Pocket ID lets users change their own username by default (`allowOwnAccountEdit`), so any `jellyfin-users` member can do this. | Build the ADR as written, run the check, record the real result. **Q1** below. The PR stays a draft until the owner answers. |
| R2 | Decision 6: `EnableAuthorization` off | In that mode the plugin creates a new account with `EnableAllFolders = false` and no folders. A new SSO user signs in and sees **no libraries**. | An administrator grants libraries per user in Jellyfin, once. Goes into the rollout plan and `docs/oidc-pocket-id.md`. |
| R3 | NFS section step 6: `persistence.media.nfsServer` / `nfsPath` | Those are the official chart's keys. `app-template` uses `persistence.media.server` / `path`, as decision 4 says. | The rollout plan uses `server` / `path`. |
| R4 | Decision 4: the k3d profile overrides the media volume | Changing `media` to `type: emptyDir` fails the chart schema: `server` and `path` stay in the merged values, and `null` in a second values file does not remove them. | k3d sets `persistence.media.enabled: false` and adds a second entry, `media-fixture`, mounted at the same `/media`. The base keeps the empty NFS keys. |
| R5 | T2 gate: `SerializableDictionary` shape | An entry is `<item><key><string>…</string></key><value><PluginConfiguration>…</PluginConfiguration></value></item>` (not `<OidConfig>`). `ReadXml` throws on an empty dictionary that contains whitespace, and Jellyfin then writes defaults over the file (ADR F6). | The script never pretty-prints. Proven locally: `GET /sso/OID/Get` returned the rendered provider. T2 repeats it on k3d. |
| R6 | — | Jellyfin **crashed at start** on the workstation: `The configured user limit (1024) on the number of inotify instances has been reached`. All root containers of a host share that limit, k3d nodes included. With `DOTNET_USE_POLLING_FILE_WATCHER=1` the same container started. | Set that variable in `values-k3d.yaml` only. The rollout plan has a prerequisite to check `fs.inotify.max_user_instances` on real nodes. |
| R7 | T2: plugin version `5.1.1` | `GET /Plugins` returns name `SSO-Auth`, version `5.1.1.0`, status `Active`. | Checks expect `5.1.1.0`. |
| R8 | `GET /health` probes | During start-up `/health` answers `200` with body `Degraded`, so the pod can be Ready while the API still says "Server is loading". | Keep the ADR's probes. Every test waits for `GET /sso/OID/GetNames`, not for Ready. |
| R9 | T4: `redirect_uri` equals a registered callback | Pocket ID advertises pushed authorization requests and the plugin uses them, so `redirect_uri` is not in the authorize URL. | Read it from the browser's callback request. |
| R10 | T7: rollback closes the Ingress | [tailscale-certificates.md](../../agents/tailscale-certificates.md) rule 4 forbids toggling an Ingress on the sandbox to retest. | Prove Ingress gating with a native Terraform test and a plan that is not applied. |

## Implementation choices

The ADR left these open. Each is an **implementation choice**, not an owner
decision.

| Item | Value | Why |
| --- | --- | --- |
| Config PVC | `10Gi` | Database, metadata and artwork. `local-path` does not enforce the size and cannot grow a volume. |
| `/cache` | `emptyDir`, `sizeLimit: 20Gi` | Transcode segments land here. The limit evicts the pod before it fills the node. |
| `main` resources | requests `250m` / `512Mi`, limits `4` CPU / `2Gi` | Idle is cheap; a CPU transcode uses every core it gets. |
| `sso-config` resources | requests `50m` / `64Mi`, limits `500m` / `256Mi` | A short Python script. |
| Startup probe | TCP 8096, 10 s × 30 | The official chart's values (5 minutes). |
| Liveness | `/health`, delay 10 s, period 10 s, timeout 5 s, 6 failures | The default 1 s × 3 could kill the server during a heavy CPU transcode. |
| Readiness | `/health`, delay 10 s, period 10 s, timeout 5 s, 3 failures | Same path, faster to react. |
| Homepage tile | group `Media`, icon `jellyfin.png` | First media app. |
| k3d media | two generated 60 s 720p clips, `emptyDir` `2Gi` | No download, no licence question. |
| T8 transcode budget | the 60 s clip transcodes in 60 s or less (`speed` ≥ 1.0x) | Slower than realtime means playback stalls. |

## Architecture

```text
tailnet client ──HTTPS──► Tailscale Ingress jellyfin${ts_suffix} (Terraform)
                              │ HTTP
                              ▼
        Service app-jellyfin:8096 ─► Deployment app-jellyfin (1 replica, Recreate)
           ├─ init sso-config   ◄── env from Secret jellyfin-oidc
           │     writes /config/plugin-cache, plugins/sso-authentication_5.1.1,
           │     plugins/configurations/SSO-Auth.xml (0600)
           ├─ init media-fixture (k3d only) writes two clips to /media
           └─ main  /config PVC (rw) · /media (ro) · /cache emptyDir
Pocket ID operator ── reads the two CRs ──► writes Secret jellyfin-oidc
Pocket ID ◄── OIDC (client jellyfin, group jellyfin-users) ── plugin
```

## Object inventory

| Object | Name | Owner |
| --- | --- | --- |
| Namespace | `jellyfin` | `terraform/jellyfin.tf`, count on `var.argocd_enabled` |
| Ingress | `jellyfin`, class `tailscale`, host `jellyfin${local.ts_suffix}` | `terraform/jellyfin.tf`, count on `argocd_enabled && jellyfin_enabled && tailscale_operator_enabled` |
| Homepage tile | `local.homepage_annotations["jellyfin"]` | `terraform/locals.tf` |
| Argo row | `app-jellyfin`, wave 10 | `features.yaml` (off), `features.k3d.yaml` (on, `values-k3d.yaml`) |
| Deployment, Service, PVC | `app-jellyfin` | chart |
| `PocketIDUserGroup` | `jellyfin-users` | `rawResources.pocket-id-group` |
| `PocketIDOIDCClient` | `jellyfin` | `rawResources.pocket-id-client` |
| Secret | `jellyfin-oidc` | pocket-id-operator |
| Reloader Role and RoleBinding | in `jellyfin` | `platform-reloader`, from `reloader.namespaces` |

No ConfigMap, no SopsSecret, no `secretsPath`, no database, no CronJob, no
NetworkPolicy (the module writes those only for `platform-apps`).

## The `jellyfin-oidc` path

1. Argo applies the group and client CRs. The operator creates the client in
   Pocket ID and writes Secret `jellyfin-oidc` in `jellyfin`.
2. `sso-config` reads `issuer_url`, `client_id` and `client_secret` with
   required `secretKeyRef`s. Until the Secret exists the pod waits in
   `CreateContainerConfigError`; nothing starts without SSO settings.
3. The script writes them into `SSO-Auth.xml` on the config PVC, mode `0600`,
   through a temp file, a parse check and `rename`. It sets the seven managed
   fields only and keeps `CanonicalLinks` and all other fields.
4. The existing file does not parse → exit 1, file untouched.

`docs/agents/secret-exceptions.md` needs two edits: a new entry for the secret
copy on the PVC (ADR-005 exception), and `jellyfin` in the namespace list of
the pocket-id-operator entry.

Pins live in `env` (`PLUGIN_VERSION`, `PLUGIN_SHA256`), so an upgrade changes
two lines. Renovate does not see them (ADR F9).

## Reloader (ADR-015)

- `controllers.main.annotations`: `secret.reloader.stakater.com/reload:
  "jellyfin-oidc"`. That is the complete list; `check-jellyfin.sh` compares it
  with the Secrets in the render.
- `jellyfin` joins `reloader.namespaces`. `check-reloader-namespaces.sh` gets
  the `tf` map entry and the `case` arm.
- `reloadOnCreate` may restart the pod once after the first Secret creation.

## Test plan mapping

| ADR test | How it is satisfied on k3d | Plan task |
| --- | --- | --- |
| T1 | `scripts/check-jellyfin.sh` renders with empty NFS (must fail), with NFS values, and with `values-k3d.yaml` | 2, 3, 7 |
| T2 | `GET /Plugins` as `jf-admin` shows `SSO-Auth` `5.1.1.0` `Active`; `GET /sso/OID/GetNames` lists `pocket-id`; `GET /sso/OID/Get` returns the rendered fields | 9 |
| T3 | Offline: wrong sha256, empty key, corrupt XML through the real script. Live: throwaway pods for a wrong sha256 and a missing Secret, corrupt XML on the PVC, unloadable DLL | 3, 10 |
| T4 | Browser logins with two throwaway users; both callback paths; the `jf-admin` name check (expected to fail, R1) | 9 |
| T5 | Self-service link to a local user, pod restart, secret rotation by annotation | 9 |
| T6 | Egress blocked with a cached zip, then PVC and pod deleted | 10 |
| T7 | `terraform/tests/jellyfin.tftest.hcl`, the check scripts, an unapplied plan with `jellyfin_enabled = false`, and the row disabled live | 4, 5, 10 |
| T8 | Web playback, one forced transcode, Quick Connect on a native client | 9 |
| T9 | **Out of scope.** Consumer-side, in the rollout plan | 11 |

The media stand-in replaces NFS on k3d, so the sandbox proves neither the NFS
mount nor export permissions. It does prove `/media` is read-only in the pod.

## Open question for the owner

- **Q1. An SSO login can take over a local Jellyfin account by name (R1).**
  T4 cannot pass with the decisions as written. Every option changes or extends
  a decision, so it needs the owner's answer.
  - A (recommended): add a managed field `DefaultUsernameClaim` = `sub`. The
    link key becomes the immutable Pocket ID user id, which matches no local
    name, and a renamed Pocket ID user keeps their account. Cost: a new account
    is named with that id until an administrator renames it. The administrator
    has to open the account anyway to grant libraries (R2), and a rename keeps
    the link. One line in the script plus an ADR-056 amendment.
  - B: set `allowOwnAccountEdit` to `false` in Pocket ID, so only its
    administrators choose usernames. No Jellyfin change, but it applies to every
    app and every user, and an administrator can still create a colliding name.
  - C: accept the risk for v1 and reword T4. Any `jellyfin-users` member can
    become the Jellyfin administrator.
