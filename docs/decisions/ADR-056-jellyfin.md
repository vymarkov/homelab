# ADR-056: Deploy Jellyfin on Kubernetes (Argo CD, NFS media, Pocket ID SSO)

- Status: Accepted (owner, 2026-12-24) — implementation not started
- Date: 2026-12-24
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD is the app path)
  - [ADR-005](ADR-005-sops-in-cluster.md) (app secrets; one exception below)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (OIDC apps wait for Pocket ID)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (why Jellyfin gets its own namespace)
  - [ADR-037](ADR-037-pocket-id-operator.md) (Pocket ID groups and clients as CRs, in the app's own values)
  - [ADR-041](ADR-041-bitwarden-vaultwarden.md) (the app-template + own-CR pattern copied here)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer values: NFS address)
  - [ADR-049](ADR-049-immich-kubernetes.md) (media on NFS vs in-cluster; no NFS CSI here)

## Context

The owner wants Jellyfin (media server) in the cluster, reachable over the
tailnet, with the library on the existing TrueNAS and login through Pocket ID.
There is no Jellyfin in this repo yet (`git log --all -i --grep=jellyfin` is
empty; `argocd/apps/` holds atuin, backstage, coder, forgejo, hermes-agent,
homepage, homepage-eso, litellm, onetimesecret, pocket-id, t3-relay,
vaultwarden).

### Findings (checked 2026-12-24)

- **F1. Edition.** Jellyfin is free GPL software with no paid tier, so there is
  no edition gate ([about](https://jellyfin.org/docs/general/about/)). SSO is
  **not** built in; it comes from a plugin (F4).
- **F2. Official chart.** `jellyfin` chart **3.7.0**, `appVersion` **12.4**
  (repo `https://jellyfin.github.io/jellyfin-helm`). Image
  `docker.io/jellyfin/jellyfin:12.4` (Docker Hub tag, pushed 2026-10-26, index
  digest `sha256:fea863d0cd9ec445985d9c75fc6ed64e38a1d2766cf0c250a33d553f4fc1b771`);
  port `8096`, `GET /health`, mounts `/config`, `/media`, `/cache`. `helm
  template` renders a ServiceAccount, two PVCs, a Service and a Deployment, **no
  Secret and no ConfigMap**. It has **no `extraObjects`/`rawResources`, no
  `tpl` and no `global.*` handling**, so it **cannot carry the Pocket ID CRs**
  (decision 1). Its default `media` volume is an empty 25Gi PVC, which would
  mean a running Jellyfin with an empty library if the NFS values are forgotten.
- **F3. app-template.** `bjw-s` `app-template` **4.6.2** is the chart four apps
  here already use (vaultwarden among them): `rawResources` (CRs in values,
  with `tpl`), `controllers.main.strategy: Recreate`,
  `defaultPodOptions.automountServiceAccountToken: false`, controller
  `annotations` (Reloader), `initContainers`, and `persistence` of type
  `persistentVolumeClaim` and `nfs`. A `helm template` check on 4.6.2:
  `type: nfs` with an empty `server` **fails the render** (`server not set`),
  with a value it renders an inline `nfs:` volume, and `forceRename:
  app-jellyfin` names the Service `app-jellyfin`.
- **F4. SSO plugin.** `K0lin/jellyfin-plugin-sso` **v5.1.1** (latest;
  `targetAbi 12.0.0.0`, `net10.0`; `9p4/jellyfin-plugin-sso` is archived and
  stopped at Jellyfin 10.11). Pocket ID is listed in the README. Release asset
  `sso-authentication_5.1.1.zip`, sha256
  `db126b4763bda3a3754fa2103232fc03ef1bf929cfeda35f2e9af39c875233b1`; the zip
  holds `meta.json` and three DLLs at its root. Settings are one XML file,
  `<data dir>/plugins/configurations/SSO-Auth.xml` (`PluginConfigurationsPath`
  at Jellyfin tag `v12.4`; image sets `JELLYFIN_DATA_DIR=/config`). `OidSecret`
  is a plain field of that XML: **no env var or file reference exists**. The
  same XML also holds the account links the plugin writes at login
  (`CanonicalLinks`). Provider settings are `OidConfigs[<provider>]`
  (`PluginConfiguration.cs` at `v5.1.1`) with fields `OidEndpoint`,
  `OidClientId`, `OidSecret`, `Enabled`, `EnableAuthorization`,
  `PreserveAdminPermissions`, `SchemeOverride`, `RoleClaim`, `OidScopes`,
  `DefaultUsernameClaim`; the dictionary uses the plugin's own
  `SerializableDictionary` XML shape. Provider add/get/delete is an admin-only HTTP API
  (`RequiresElevation`). The plugin starts a login at `/sso/OID/start/{provider}`
  (callback `/sso/OID/redirect/{provider}`); the short form `/sso/OID/p/{provider}`
  calls back on `/sso/OID/r/{provider}`. It builds `redirect_uri` from the
  request unless `SchemeOverride` is set. With `EnableAuthorization` off it
  does not read roles or touch administrator status; with it on, administrator
  status follows `AdminRoles`.
- **F5. Image tools.** The final `jellyfin/jellyfin:12.4` image **has no
  `python3`, `unzip` or `busybox`**: `python3` appears only in the build stage
  `web` of jellyfin-packaging's Dockerfile, and `docker run` of the digest in F2
  confirms it (it has `curl`, `sha256sum`, `openssl`). It has no `USER`, so the
  pod runs as **root** (uid 0). An init step therefore needs its own image.
  House pattern for a script image: pinned third-party image
  (`amazon/aws-cli` in the vaultwarden backup). Candidate:
  `python:3.13-slim@sha256:8ecf205d1da0963036b80808e1d91b2a92c6eb305ecf9e663b5b4934e33d0f1f`
  (Docker Hub, 2026-12-23).
- **F6. Jellyfin reads XML fail-open.** `BasePlugin<T>.LoadConfiguration`
  (`BasePluginOfT.cs`, tag `v12.4`): on any read error it builds a **default**
  configuration and **writes it over the file**. A broken or half-written
  `SSO-Auth.xml` therefore silently disables SSO and drops the saved
  `CanonicalLinks`; `/health` stays green and local login keeps working. Plugin
  load faults are likewise non-fatal (`PluginManager`).
- **F7. Reloader.** `argocd/platform/reloader/values.yaml` lists the watched
  namespaces; `scripts/check-reloader-namespaces.sh` requires each listed
  namespace to exist whenever Reloader syncs: `coder`, `pocket-id` and
  `vaultwarden` are Terraform namespaces gated on `var.argocd_enabled` (not on
  the app flag). A namespace not known to the script is a violation.
- **F8. Pocket ID CRs.** ADR-037 puts the group and client CRs in the app's own
  values (vaultwarden: `rawResources` `pocket-id-group` and `pocket-id-client`,
  `Prune=false,Delete=false`, row sets `pocketIdClient: "true"` and
  `waitForCrds: "true"`). The shared chart `helm/charts/pocket-id-clients` is
  for apps whose chart cannot carry CRs (Argo CD, Homepage, LiteLLM, Hermes).
  **Owner decision (2026-12-24):** no new client goes into that shared chart;
  new apps carry their CRs in their own values. The operator's credentials
  Secret holds `client_id`, `client_secret` and `issuer_url` (ADR-037). Client
  secrets are rotated by hand only: annotation
  `pocketid.internal/regenerate-client-secret=true` on the client CR
  ([oidc-pocket-id.md](../oidc-pocket-id.md)).
- **F9. Renovate.** `renovate.json5` tracks `chartVersion` in
  `argocd/config/features*.yaml`, Dockerfiles and Terraform; it does **not**
  read image tags or digests in Argo values files. Image pins there are bumped
  by hand.
- **F10. TrueNAS.** NFS share fields are documented on
  [Adding NFS Shares](https://www.truenas.com/docs/scale/shares/nfs/addingnfsshares/);
  the owner's NAS runs TrueNAS 25.10.x (checked 2026-12-24; the NFS share field for read-only is `ro` in its API).

## Options

### Chart
- **A. `app-template` 4.6.2 with the Jellyfin container written in values
  (chosen).** CRs, Reloader annotations, `Recreate`, init container and NFS all
  live in one values file, as in vaultwarden. Cost: the Deployment is ours, not
  the official chart's (probes, ports, mounts are written by hand).
- B. Official `jellyfin` chart. Less YAML, but it cannot carry the CRs, so the
  client would go into the shared `pocket-id-clients` chart: rejected by the
  owner (F8).

### Media library
- **A. NFS from TrueNAS, read-only (chosen).** Chart-native, no copy. Needs an
  export reachable from the nodes; server/path are consumer values.
- B. In-cluster `local-path` PVC. Needs a copy; bound to one node's disk.
- C. `hostPath`. Pins the pod to a node; bypasses the PVC model.

### Login
- **A. Pocket ID through the K0lin plugin, rendered by an init container
  (chosen).** Cost: third-party plugin, client secret in a file on the PVC.
- B. Local Jellyfin accounts only. No third-party code; no SSO.
- C. Plugin configured by hand in the admin UI. Secret outside GitOps, lost
  with the PVC.

### Who is an administrator (inside option A)
- **A. Pocket ID group gates access only; administrators are managed in
  Jellyfin (chosen).** One group (`jellyfin-users`), plugin `EnableAuthorization` **off**. No `groups` scope/claim
  mapping, no chart change.
- B. Role mapping from Pocket ID (`jellyfin-admins` → `AdminRoles`,
  `EnableAuthorization` on). A second group is now cheap (two group CRs in
  Jellyfin's own values), but B still needs the `groups` scope and claim,
  role/demotion semantics and their tests with no v1 need; kept as a later
  amendment. **A stays:** the shared-chart limit was only one of B's costs.

### Transcoding
- **A. CPU only (chosen).** No node dependency.
- B. Intel iGPU `/dev/dri`. Needs a node with the device; cannot run on k3d.
- C. NVIDIA. Needs a device plugin and runtime class not present.

### Exposure
- **A. Tailscale Ingress, tailnet only (chosen).** House style.
- B. Plus a public tunnel (ADR-036). Larger attack surface.
- C. ClusterIP only. Unusable day to day.

## Decision

1. **Argo app `app-jellyfin`.** A helm row in `argocd/config/features.yaml`
   copying `app-vaultwarden`: chart `app-template` **4.6.2**
   (`https://bjw-s-labs.github.io/helm-charts`), `valuesPath:
   argocd/apps/jellyfin`, `createNamespace: "false"`, `pocketIdClient: "true"`,
   `waitForCrds: "true"`, wave **≥ 10** (ADR-006), `enabled: "false"` in the
   base and on in the profiles that run it. The Jellyfin container (image,
   port `8096`, `/health` probes, mounts) is written in
   `argocd/apps/jellyfin/values.yaml`. Terraform `jellyfin_enabled` (default
   `false`) gates only the Tailscale Ingress and the Homepage annotation;
   `examples/complete/main.tf` gets a literal `jellyfin_enabled = true`. **The
   Pocket ID group and client CRs live in this values file** (decision 6), not
   in `helm/charts/pocket-id-clients` (owner decision, F8): no
   `local.pocketid_clients` entry and no `pocket-id-clients` change.
   Other touchpoints from the
   [`adding-an-app`](../../.agents/skills/adding-an-app/SKILL.md) skill: a
   `jellyfin` entry in `local.homepage_annotations` (`terraform/locals.tf`,
   pod selector `app.kubernetes.io/instance=app-jellyfin`; no `homepage` block
   on the row, as vaultwarden) and the `check-homepage-*` and
   `check-pocket-id-clients.sh` scripts. **Cluster prerequisite**
   ([cluster-prereqs.md](../agents/cluster-prereqs.md)): every node that can run
   the pod needs the NFS client; the implementation PR adds that row to the
   table and checks it on the target kubecontext.
2. **Namespace `jellyfin`** (own namespace, not `platform-apps`: the OIDC Secret
   must not be visible to other apps, ADR-019 review). Terraform
   `kubernetes_namespace_v1.jellyfin` uses `count = var.argocd_enabled`,
   **not** the app flag, because it is in `reloader.namespaces` (F7); add it
   to the `tf` map and the `case` of `scripts/check-reloader-namespaces.sh`.
3. **Workload.** One controller `main`, `forceRename: app-jellyfin`, image
   `docker.io/jellyfin/jellyfin:12.4` plus the digest checked at implementation
   (F2), bumped by hand (F9). `strategy: Recreate`: the config PVC is RWO on
   `local-path`, so a rolling update could run two pods on one node against one
   SQLite; a short outage on each update is accepted.
   `defaultPodOptions.automountServiceAccountToken: false`. The pod keeps
   running as root (F5); non-root with a shared UID/GID is a later hardening,
   gated by a write test on the PVC. Probes: TCP startup, `GET /health`
   live/ready (the official chart's values).
4. **Storage.** `persistence.config`: `persistentVolumeClaim`, `local-path`,
   RWO, size set at implementation, annotation `Delete=false,Prune=false` (as
   vaultwarden), mounted at `/config` in `main` and the init container (the
   database is SQLite, so the one-URI rule does not apply). `persistence.media`:
   `type: nfs`, mounted at `/media` with `readOnly: true`; `server` and `path`
   come from the consumer overlay (ADR-040: the app name goes in
   `argocd_overlay_apps`, the file in the consumer's overlay directory), never
   from this repo. The values here keep `server`/`path` **empty** on purpose:
   app-template then fails the render (`server not set`, F3), so a consumer who
   forgets the overlay gets a failed sync, not a Jellyfin with an empty
   library. The k3d profile overrides the media volume with the stand-in from
   the Test plan. `/cache` is an `emptyDir`. **No backup in v1:** loss of the
   config PVC (users, watch history, account links, library metadata) means
   setup wizard, rescan and re-linking; the library on TrueNAS is untouched.
   A backup CronJob (vaultwarden pattern, ADR-041) is a later amendment.
5. **Network.** Terraform `kubernetes_ingress_v1` with class `tailscale` (as
   `vaultwarden`), host `jellyfin<tsSuffix>.<baseDomain>`, annotations
   `local.tailscale_ingress_annotations` merged with
   `local.homepage_annotations["jellyfin"]`. Tailscale terminates TLS; the
   backend is HTTP `8096` on Service `app-jellyfin` (name set by `forceRename`,
   F3). The plugin builds its
   callback from the request, so the XML sets `SchemeOverride` to `https`
   (Jellyfin ignores forwarded headers while `KnownProxies` is empty).
6. **SSO.** The values file carries two `rawResources`, in the shape of
   vaultwarden's, both `Prune=false,Delete=false`: a `PocketIDUserGroup`
   **`jellyfin-users`** and a `PocketIDOIDCClient` **`jellyfin`** (confidential,
   PKCE, `allowedUserGroups: [jellyfin-users]`). Callbacks (with
   `global.tsSuffix`/`global.baseDomain`, `clusterParams` as for vaultwarden):
   `https://jellyfin<tsSuffix>.<baseDomain>/sso/OID/redirect/pocket-id` and
   `.../sso/OID/r/pocket-id`. `secret.name: jellyfin-oidc` (keys `client_id`,
   `client_secret`, `issuer_url`). Because the CRs are part of the app, they
   exist exactly while the row is enabled. Access is decided by Pocket ID;
   membership stays in the Pocket ID UI. The plugin runs with
   `EnableAuthorization` off and `PreserveAdminPermissions` on, provider key
   `pocket-id`; administrators are chosen in the Jellyfin UI. The provider
   sets `DefaultUsernameClaim` = `sub`, so SSO links key on the immutable
   Pocket ID user id, not on a user name (Amendment 2026-12-25). A local
   break-glass administrator named `jf-admin` is created in the setup wizard;
   local login stays enabled. The login button
   is the plugin's start URL `/sso/OID/start/pocket-id`.
7. **Plugin install and config (an ADR-005 exception).** An init container
   (`controllers.main.initContainers`) on the pinned **Python image (F5)**,
   `/config` mounted, runs at every start:
   (a) keeps the verified zip at `/config/plugin-cache/` — download from the
   GitHub release only when the cached file is missing or its sha256 differs
   from the pin; a mismatch fails the pod; (b) extracts it to
   `/config/plugins/sso-authentication_5.1.1` and removes other
   `sso-authentication_*` directories; (c) updates
   `/config/plugins/configurations/SSO-Auth.xml`: **parse the existing file; if
   it exists and does not parse, exit non-zero and leave it untouched** (F6:
   Jellyfin would overwrite it with defaults); set only the managed fields of
   the `pocket-id` provider (endpoint from `issuer_url`, client id/secret,
   `Enabled`, `SchemeOverride`, `EnableAuthorization`, `PreserveAdminPermissions`,
   `DefaultUsernameClaim` = `sub`);
   keep `CanonicalLinks` and every other field; write to a temp file, parse it
   back, `rename`, mode `0600`. Any missing Secret key or failed step fails the
   pod; Jellyfin never starts without a rendered SSO config. The three values
   reach the init container as `secretKeyRef` env from `jellyfin-oidc`; the
   script is inline in values (`command`/`args`), so no ConfigMap is added. Files survive pod
   recreation (both paths are on the PVC) and a PVC rebuild is repaired by the
   next start. The cluster issuer comes from the Secret, so no public or
   overlay value duplicates it. Exceptions doc: add this path to
   [secret-exceptions.md](../agents/secret-exceptions.md) (same kind as the
   Hermes `.env`). Only the init container and the operator-created Secret
   touch `jellyfin-oidc`; the namespace holds no other app.
8. **Reloader (ADR-015).** The workload reads one Secret, **`jellyfin-oidc`**
   (from the init container) and no ConfigMap. `controllers.main.annotations`
   carries `secret.reloader.stakater.com/reload: "jellyfin-oidc"`. Add
   `jellyfin` to `reloader.namespaces` (decision 2). A rotated client secret
   restarts the pod and the init step rewrites the XML; `reloadOnCreate`
   covers first creation.
9. **Cutover and rollback.** New app, no legacy source. The Secret always
   wins: managed fields are rewritten at every start, so a value typed into the
   plugin UI is overwritten (links, and unmanaged fields, are kept). A bad
   render fails the pod, it does not fall back. **Rollback** (the ApplicationSet
   keeps resources when a row is disabled, `preserveResourcesOnDeletion`):
   (1) close the Ingress by `jellyfin_enabled = false`; (2) disable the Argo
   row in the overlay/profile; (3) delete the Deployment and Service by hand
   (they are left running without an owner). The namespace and the PVC stay (the namespace is
   not deleted: that would delete the PVC and run the Pocket ID client
   finalizer); the Pocket ID CRs (in this app's values) are
   `Prune=false,Delete=false`, so disabling the row does not delete them; the
   owner removes them when wanted. Local accounts keep working.
10. **Transcoding.** CPU only: no `/dev/dri`, no GPU `nodeSelector`; resource
    requests/limits are chosen at implementation. Hardware transcoding is a
    later amendment.

## Consequences

- **Trust.** A third-party plugin (GPL, single maintainer fork) runs inside the
  server and handles login. Pinned by sha256; upgrades are a deliberate bump
  of version plus checksum (F9: Renovate does not do it).
- **Secret on disk.** `OidSecret` sits in plain text in `SSO-Auth.xml` on the
  config PVC and in whatever copies that PVC (node disk, any future backup).
  Rotating the client rewrites it at the next start. This is the ADR-005
  exception in decision 7.
- **Fail-open plugin.** If the plugin fails to load, Jellyfin still starts with
  local login only, and `/health` stays green (F6). The init step cannot prove
  the plugin is active, so the Test plan checks it before the Ingress is used.
- **First-run wizard is unauthenticated.** Whoever reaches the service first
  creates the administrator. Reach is tailnet-only, and the owner completes the
  wizard (`jf-admin`) right after the first sync, before adding users to
  `jellyfin-users`.
- **Access model.** Pocket ID group membership decides who may log in; being
  an administrator is decided in Jellyfin. Removing a user from the group stops
  new SSO logins but does not end their existing Jellyfin session or remove
  their Jellyfin account.
- **SSO identity is keyed by `sub`** (Amendment 2026-12-25). An SSO login
  cannot link to an existing local account by name: a first login creates an
  account named with the user's Pocket ID user id until an administrator
  renames it. `jf-admin` stays a local-only break-glass account; the Test plan
  checks it.
- **No logout callback.** Logging out of Jellyfin does not log out of Pocket ID.
- **TVs and phones outside the tailnet cannot connect.** Accepted for v1.
- **Single replica, SQLite, `Recreate`.** No HA; each update has a short outage.
- **Runs as root** (F5). Blast radius: the pod's writable paths are `/config`,
  `/cache`, and the read-only NFS mount; the ServiceAccount token is not
  mounted.
- **NFS.** If the export is down, library reads fail but login does not.
  `inotify` does not see changes made on the NFS server (inotify(7)), so
  Jellyfin must scan the library on a schedule; real-time monitoring is not
  relied on. The chart README documents `fs.inotify.max_user_*` limits for
  large libraries.
- **No backup in v1** (decision 4).

## Connecting the TrueNAS NFS export

Consumer-side steps; placeholders stay placeholders in this public repo. UI
names follow the TrueNAS
[Adding NFS Shares](https://www.truenas.com/docs/scale/shares/nfs/addingnfsshares/)
page (checked 2026-12-24; wording differs between versions, and the owner's
version is unknown).

1. **Dataset.** Keep the library in one dataset, e.g. `/mnt/<pool>/media`.
   Pick or create a user/group that can read every file in it
   (`<media-user>`).
2. **NFS service.** *System > Services > NFS*: running and *Start
   Automatically*. NFSv4 is enough (TCP 2049).
3. **Share.** *Shares → Unix (NFS) Shares → Add*: *Path* `/mnt/<pool>/media`;
   *Advanced Options*: *Read-Only* on; *Networks*: the node address range(s)
   only (empty allows every client); *Mapall User/Group*: `<media-user>` /
   `<media-group>` so every client UID reads as that user. Mapall applies to
   every allowed client, which is why *Networks* must be narrow.
4. **Node client.** Every node that can run the pod needs the NFS client
   (`nfs-common` on Ubuntu/Debian, `nfs-utils` on RHEL family). The pod uses
   the kubelet's inline `nfs:` volume (F3); no CSI driver.
5. **Check from a node** before Argo syncs (`showmount` may list nothing on an
   NFSv4-only server; the mounts are the real check):
   ```bash
   sudo mkdir -p /mnt/t
   sudo mount -t nfs -o ro,nfsvers=4 <truenas-ip>:/mnt/<pool>/media /mnt/t
   ls /mnt/t && touch /mnt/t/x    # ls works; touch fails (client ro)
   sudo umount /mnt/t
   sudo mount -t nfs -o rw,nfsvers=4 <truenas-ip>:/mnt/<pool>/media /mnt/t
   touch /mnt/t/x                 # must fail too: the export itself is read-only
   sudo umount /mnt/t
   ```
6. **Give the values to the deployment** (private `homelab-infra` consumer
   overlay, ADR-040): `persistence.media.server: <truenas-ip>` and
   `persistence.media.path: /mnt/<pool>/media` (the keys
   `argocd/apps/jellyfin/values.yaml` reads). The server address and path never land in this
   repo.
7. **Stop conditions.** Export not mountable → share disabled or *Networks*
   misses the node. `Permission denied` on `ls` → Mapall user lacks read on the
   dataset ACL. The read-write `touch` succeeds → *Read-Only* is not set on the
   share; fix before going on. Pod `ContainerCreating` with `mount.nfs` errors
   → node lacks the client or blocks 2049.

## Test plan

Prove on the reused k3d sandbox with
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md).
On k3d the media volume is an `emptyDir`-style stand-in that an init step
fills with two sample files before it is mounted read-only; real NFS is
verified on a real node (T9).

- **T1.** `helm template` (`app-template` 4.6.2 + values, release
  `app-jellyfin`): Service `app-jellyfin:8096`; Deployment with the Reloader
  annotation for `jellyfin-oidc`, `Recreate`, no mounted ServiceAccount token,
  and the init container; the two Pocket ID CRs render with `Prune=false,
  Delete=false`; with the empty NFS values the render **fails** (`server not
  set`).
- **T2.** Pod `Ready`; `GET /Plugins` (admin) shows the SSO plugin `Active`
  version `5.1.1`; unauthenticated `GET /sso/OID/GetNames` lists `pocket-id`.
  **Gate:** the XML the init script writes for the `OidConfigs` dictionary has
  the plugin's own `SerializableDictionary` shape (field names are fixed in
  F4); proven by reading it back through the plugin's `OID/Get` and by a login.
- **T3.** Failure modes: wrong sha256 → pod fails; missing `jellyfin-oidc` or
  key → pod fails; **corrupt `SSO-Auth.xml` → init exits non-zero and the file
  is unchanged** (Jellyfin does not overwrite it); an unloadable DLL → T2
  fails (the check, not `/health`, is the gate).
- **T4.** Login: a `jellyfin-users` member signs in through Pocket ID; a
  non-member is refused by Pocket ID. The `redirect_uri` the plugin sends
  equals a registered callback (`https`, correct host) for both `/start/` and
  `/p/` flows, and the issuer is reachable from the pod. A Pocket ID user whose
  name equals `jf-admin` does **not** take over the local administrator; the
  first login creates a separate account named with the user's `sub`
  (Amendment 2026-12-25).
- **T5.** Links survive a restart: link an OIDC identity to a local user with a
  different name, restart the pod, sign in again, same Jellyfin user ID.
  Rotate the client secret by annotating the client CR
  (`pocketid.internal/regenerate-client-secret=true`, after reading the
  operator release notes): Reloader restarts the pod, the XML changes
  (`sha256sum`), login works, links remain.
- **T6.** Delete the PVC and the pod: next start reinstalls the plugin and
  re-renders the XML; GitHub unreachable with a cached zip on the PVC still
  starts.
- **T7.** Gating: with `jellyfin_enabled=false` and `argocd_enabled=true` the
  namespace exists and there is no Ingress; with the row disabled no
  Deployment is rendered and the CRs are not pruned.
  `scripts/check-reloader-namespaces.sh`, `check-pocket-id-clients.sh` and the
  `check-homepage-*` scripts pass. Rollback per decision 9 leaves the PVC and
  the namespace.
- **T8.** Clients: web login and Quick Connect on one native client; direct
  play of a sample file; one forced CPU transcode that finishes within the
  agreed time on the sandbox.
- **T9.** Real node: the NFS mount is read-only on the server (checked as in
  the NFS section), a library scan sees the files, a file added on TrueNAS
  appears after the scheduled scan, and a NAS outage then recovery does not
  need a pod re-creation beyond a restart. inotify limits are enough.

## Amendment (2026-12-25): SSO links by `sub`, not by user name

Owner answered the implementation question Q1 with option A: SSO accounts are
matched by the immutable Pocket ID user id (`sub`), not by user name. This
changes decisions 6 and 7, the "Account takeover by name" consequence and T4.

- **What changes.** The init step (decision 7) also sets the provider field
  `DefaultUsernameClaim` to `sub`, rewritten at every start like the other
  managed fields. In plugin v5.1.1
  `AuthorizationEvaluator.ResolveOidcUsername` takes the claim named by
  `DefaultUsernameClaim` (default `preferred_username`), and
  `CreateCanonicalLinkAndUserIfNotExist` looks the local user up by that value
  and keys the `CanonicalLinks` entry by it. A `sub` (a Pocket ID UUID) never
  equals a local account name, so an SSO login can no longer link to or sign
  in as `jf-admin` or any other existing account.
- **First login.** A `jellyfin-users` member with no link gets a new Jellyfin
  account named with the UUID (`sub`) and no folders; an administrator renames
  it and grants libraries (R2). Renaming the account in Jellyfin or the user in
  Pocket ID keeps the link, because it is keyed by `sub`.
- **T4.** Additionally, the member renamed to `jf-admin` in Pocket ID gets a
  separate account named with its `sub`; the local administrator is untouched.
- **Manual linking (observed 2026-12-25).** The "Link account" button at
  `/SSOViews/linking` does not work in plugin v5.1.1. The callback page built by
  `WebResponse.Generator` removes `jellyfin_credentials` before it calls
  `link()`, so no `POST /sso/OID/Link/...` is sent and the flow continues as a
  normal sign-in: a new UUID-named account for a user without a link. Supported
  paths: the first-login account above (rename it, grant libraries), or an
  administrator links an existing account through
  `POST /sso/OID/Link/pocket-id/{jellyfinUserId}` with the data of an unused
  OIDC state. T5 uses the second path.
