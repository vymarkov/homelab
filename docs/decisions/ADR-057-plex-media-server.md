# ADR-057: Deploy Plex Media Server for TV clients (Argo CD, LAN host network, NFS media)

- Status: Accepted (owner, 2026-12-25)
- Date: 2026-12-25
- Deciders: owner
- Related:
  - [ADR-056](ADR-056-jellyfin.md) (Jellyfin: same library, same app-template pattern; Plex runs beside it)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD is the app path)
  - [ADR-005](ADR-005-sops-in-cluster.md) (app secrets; why no claim token goes through Git)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (OIDC ordering; not used here, see decision 7)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader; nothing to watch, see decision 8)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (own namespace: it is `privileged`)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer values: NFS address)

## Context

The owner wants to watch the NAS library in the **Plex apps on TVs**. ADR-056
gave the lab Jellyfin, but Jellyfin is tailnet-only and TVs that cannot run
Tailscale (Samsung, LG) cannot reach it. Plex has native apps on almost every
TV platform. This ADR adds Plex Media Server (PMS) next to Jellyfin; it does
not replace it.

Owner intake (2026-12-25): scope is PMS for the own library (no Live TV/DVR);
**no Plex Pass**, free tier only; TVs reach Plex over the **home LAN through
host networking**, the tailnet Ingress is kept for the web UI; **Plex and
Jellyfin both stay**, on the same read-only NFS export.

### Findings (checked 2026-12-25)

- **F1. Edition: remote video needs Plex Pass.** Since 2025-04-29, remote
  playback of personal video needs a Plex Pass on the server admin's account, or a
  Plex Pass or Remote Watch Pass on the viewer's account. The affected apps are
  Android, iOS, PlayStation, desktop, Roku, "Smart TV supported models", the web
  app and Xbox. Plex says that "eventually all apps and platforms will be affected"
  ([requirements](https://support.plex.tv/articles/requirements-for-remote-playback-of-personal-media/),
  last modified 2026-04-10). "Remote" means any connection that is not
  detected as being "on the same subnet of the same local network". Plex names
  "VPNs" and "running apps or servers inside a container/virtualization and not
  using host networking" as causes of non-local detection. Music and photos
  are exempt.
- **F2. Edition: settings that would fix detection need Plex Pass too.**
  *LAN Networks* (which networks count as local), *Remote streams allowed per
  user* and *Webhooks* all need the admin's Plex Pass
  ([network settings](https://support.plex.tv/articles/200430283-network/),
  last modified 2025-09-23). Hardware-accelerated transcoding is a Plex Pass
  feature of the server owner
  ([hardware streaming](https://support.plex.tv/articles/115002178853-using-hardware-accelerated-streaming/)).
  On the free tier, therefore, a TV plays video only when PMS sees it in
  PMS's own subnet. That is the home LAN only when the pod uses the node's
  network namespace.
- **F3. "Allowed without auth" is admin access.** The same page: any app
  connecting through that list "will be treated as the admin/owner". It
  accepts private addresses only.
- **F4. Login.** PMS authenticates through plex.tv accounts only. There is no
  OIDC, SAML or plugin path, so Pocket ID cannot gate it. On the free tier,
  viewers are Plex accounts the owner shares libraries with, or Plex Home
  *managed* users. Inviting an existing Plex account into the Home needs the
  admin's Plex Pass
  ([creating a Plex Home](https://support.plex.tv/articles/204234323-creating-a-plex-home/),
  [example setup](https://support.plex.tv/articles/204234313-example-plex-home-setup/)).
- **F5. Image.** `plexinc/pms-docker` (vendor image, Ubuntu 24.04 + s6-overlay).
  Version tag `1.43.6.11212-fa660d0cd`, Docker Hub digest
  `sha256:78be67b5a53da4ca21c9c78614486b9e54a39715f2c4eb558b451c7ff49e02ff`
  (pushed 2026-12-01). The `public` and `beta` tags ship **no PMS binary**:
  they download and install PMS at every start
  ([README](https://github.com/plexinc/pms-docker)). The container starts as
  root and runs PMS as the image's `plex` user (`useradd` in the Dockerfile;
  `PLEX_UID`/`PLEX_GID` change it). Port `32400/tcp` is required; GDM discovery
  uses `32410`, `32412`, `32413` and `32414/udp` (not `32411`). `1900/udp` and
  `32469/tcp` belong to DLNA, which is off by default (`DlnaEnabled=0`) and has
  no authentication ([ports](https://support.plex.tv/articles/201543147-what-network-ports-do-i-need-to-allow-through-my-firewall/)).
  A local run of the pinned image listened only on `32400/tcp` and the four GDM
  ports. The volumes are `/config` (database; "file locking ... is not
  default on NFS or SMB"; it can grow to hundreds of GB) and `/transcode`;
  `/data` is only an example media mount. Defaults seen in that run:
  `RelayEnabled=1`, `autoEmptyTrash=1`.
- **F6. First-run script.** `root/etc/cont-init.d/40-plex-first-run` returns
  early only when `/.firstRunComplete` exists. That marker is in the container
  filesystem, not on `/config`, so a **new container** applies `ADVERTISE_IP`
  (→ `customConnections` in `Preferences.xml`) and `ALLOWED_NETWORKS` (→
  `allowedNetworks`) at every pod start. `PLEX_CLAIM` (or `PLEX_CLAIM_FILE`) is
  exchanged at `api.plex.tv/api/claim/exchange` only while no server token
  exists. A claim token from `plex.tv/claim` is valid for minutes (chart
  values comment: "only valid for a few minutes").
- **F7. Official chart.** `plex-media-server` **1.9.0** (`appVersion`
  `1.43.0`, repo `https://raw.githubusercontent.com/plexinc/pms-docker/gh-pages`).
  `helm template` renders a ServiceAccount, a Service and a StatefulSet; it has
  `extraManifests`, `pms.claimSecret`, `extraVolumes`, `hostNetwork` and
  ingress keys. It has **no typed NFS volume**, so an empty NFS server would not
  fail the render (compare F8).
- **F8. app-template.** `app-template` **4.6.2**, as for Jellyfin (ADR-056 F3).
  `type: nfs` with an empty `server` fails the render (`server not set`);
  `forceRename` names the Service; it supports `defaultPodOptions.hostNetwork`.
  With `hostNetwork: true` it renders `dnsPolicy: ClusterFirstWithHostNet`
  (`_dnsPolicy.tpl`), so the pod still resolves through CoreDNS. String env
  values go through `tpl` (`_env.tpl`): `ADVERTISE_IP` renders the real
  tailnet URL. Read-only is set per mount
  (`advancedMounts.main.main[0].readOnly`), as in
  `argocd/apps/jellyfin/values.yaml`; `persistence.<name>.readOnly` fails the
  schema.
- **F9. Prod cluster (read-only checks, 2026-12-25).** Talos v1.14, four nodes
  on one home-LAN /24 (addresses not recorded in this public repo), flannel,
  storage class `local-path` only, **no LoadBalancer implementation**, no GPU
  resources. Each worker has 2 vCPU and 8 GiB of memory. PodSecurity
  **`baseline` is enforced**: a server-side dry-run of a `hostNetwork` **Pod**
  in the `jellyfin` namespace is refused (`violates PodSecurity "baseline:latest":
  host namespaces`). The same spec as a **Deployment** is admitted with only a
  warning: enforcement applies to Pods
  ([Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/)).
  The storage class binds `WaitForFirstConsumer` with `reclaimPolicy: Delete`.
  Namespaces that need more carry the
  `pod-security.kubernetes.io/*: privileged` labels from Terraform
  (`terraform/tailscale.tf`, `terraform/gha-runners.tf`). No Service uses a NodePort in
  32400–32469 today. The NFS client already works on the nodes (Jellyfin's NFS
  mount is running).
- **F10. Renovate.** It does not read image tags in Argo values files
  (ADR-056 F9). The Plex image pin is bumped by hand.
- **F11. An unclaimed server is open to its own subnet.** Local test of the
  pinned image (2026-12-25, unclaimed, `/identity` → `claimed="0"`): a client
  in PMS's subnet that addresses it **by IP** gets `200` on `/:/prefs` and
  `/library/sections`, and `PUT /:/prefs?FriendlyName=…` changes the setting
  with no token. The same client by host name, a client in another subnet, or
  a request with `X-Forwarded-For` (Tailscale sets it) gets `401` (PMS logs it
  as `WAN`). Plex apps on the LAN also offer "An unclaimed media server has
  been found on your network. Claim it now"
  ([unclaimed server](https://support.plex.tv/articles/218136308-why-is-there-an-unclaimed-media-server-on-my-network/)),
  so any LAN account can take the server. Once claimed, local clients must
  sign in
  ([local network auth](https://support.plex.tv/articles/200890058-authentication-for-local-network-access/)).
- **F12. Remote Access is not off by default.** Unless disabled, PMS tries to
  set up Remote Access itself through UPnP / NAT-PMP
  ([remote access](https://support.plex.tv/articles/200289506-remote-access/)),
  and the setup wizard in the bundled web app sends
  `PublishServerOnPlexOnlineKey: 1`. Relay is on by default
  ([relay](https://support.plex.tv/articles/216766168-accessing-a-server-through-relay/)).

## Options

### Network path for TVs (owner chose A)
- **A. `hostNetwork` on the node's LAN address, plus a Tailscale Ingress for
  the web UI.** PMS sees LAN clients in its own subnet, so TV playback is local
  and free (F1, F2). GDM discovery works. Cost: a `privileged` namespace,
  PMS ports open on the home LAN, and the server address follows the node the
  pod runs on.
- B. Tailscale Ingress only (as Jellyfin). The TV needs a Tailscale app
  (Android TV, Apple TV; not Samsung/LG), and Plex treats the connection as
  remote, so video needs Plex Pass (F1). Rejected: no Plex Pass.
- C. MetalLB `LoadBalancer`. This is a new platform component, and PMS still
  sees clients outside its pod subnet, so video needs Plex Pass. Rejected.
- D. Router port forward and Plex *Remote Access*. This adds a public attack
  surface and still needs Plex Pass for video. Rejected.

### Chart
- **A. `app-template` 4.6.2 (chosen).** It is the same pattern as Jellyfin. A
  missing NFS overlay fails the render (F8), and the k3d media fixture is
  reused. Cost: the container, probes and mounts are written by hand.
- B. Official `plex-media-server` 1.9.0. There is less YAML, but the media
  volume would be an untyped `extraVolumes` entry with no fail-closed render
  (F7). It is also a second chart family for one media pattern.

### Claiming the server (attaching it to the owner's Plex account)
- **A. One-time claim from `127.0.0.1` through `kubectl port-forward`
  (chosen).** Nothing secret goes through Git. This is the headless setup
  path that Plex forums describe (SSH tunnel to `127.0.0.1:32400/web`). Cost:
  one manual step after the first sync and after a config PVC loss.
- B. `PLEX_CLAIM` from a SopsSecret. The token expires within minutes (F6),
  long before a commit, a review and an Argo sync complete. Rejected.

### Closing the unclaimed window (F11; added after review)
- **A. Two phases (chosen).** The base values run the pod **without**
  `hostNetwork`; the consumer overlay turns it on only after the claim. A
  guard refuses to start the host-network phase on an unclaimed `/config`.
  Cost: one more overlay commit and one pod restart, at the first deploy and
  after a config PVC loss. The end state is the owner's choice A.
- B. Claim in the same session as the first sync. Argo auto-sync starts the
  pod on the LAN before the owner opens the port-forward, and a PVC loss
  reopens the window unattended. Rejected.

### Who may watch
- **A. Plex accounts and Plex Home, managed in Plex (chosen; the only path,
  F4).**
- B. *Allowed without auth* for the LAN. Any LAN device would get admin
  access (F3). Rejected.

### Image
- **A. `plexinc/pms-docker` at a version tag plus digest (chosen).** This is the
  vendor image, and the binary is in the image (F5).
- B. `public` / `beta` tags. They download PMS at every start, so the version
  is not pinned. Rejected.
- C. `linuxserver/plex`. This is a third-party rebuild and a second image
  vendor for no gain.

## Decision

1. **Argo app `app-plex`.** Add a helm row in `argocd/config/features.yaml` that
   copies `app-jellyfin`: chart `app-template` **4.6.2**, `valuesPath:
   argocd/apps/plex`, `namespace: plex`, `createNamespace: "false"`, and
   `enabled: "false"` in the base. The k3d profile turns it on; the prod profile
   does not. A consumer turns it on with
   `argocd_app_enable_overrides = ["app-plex"]` (ADR-038); `argocd_overlay_apps`
   only attaches the overlay values (`terraform/argocd.tf`). The row has no
   `pocketIdClient` and no `waitForCrds` (decision 7). Terraform `plex_enabled`
   (default `false`) gates the namespace, the Tailscale Ingress and the Homepage
   annotation. `examples/complete/main.tf` gets a literal `plex_enabled = true`.
   Follow the other touchpoints in the
   [`adding-an-app`](../../.agents/skills/adding-an-app/SKILL.md) skill:
   `local.homepage_annotations["plex"]` (pod selector
   `app.kubernetes.io/instance=app-plex`) and the `check-homepage-*` scripts.
2. **Namespace `plex`, PodSecurity `privileged`** (owner choice A). Terraform
   `kubernetes_namespace_v1.plex` with the three
   `pod-security.kubernetes.io/{enforce,audit,warn} = "privileged"` labels, as in
   `terraform/tailscale.tf`. This is a namespace exception of the "special
   labels" kind ([terraform-k8s.md](../best-practices/terraform-k8s.md#exception)).
   `count = var.argocd_enabled && var.plex_enabled ? 1 : 0`: a privileged namespace
   exists only where Plex is on. It is not in `reloader.namespaces` (decision 8),
   so it does not need the `argocd_enabled`-only gate of Jellyfin. It is a
   namespace of its own, never `platform-apps` (ADR-019): nothing else may run
   privileged next to it.
3. **Workload.** One controller `main`, `forceRename: app-plex`, `strategy:
   Recreate`, `replicas: 1`, `automountServiceAccountToken: false`,
   `enableServiceLinks: false`. Image
   `docker.io/plexinc/pms-docker:1.43.6.11212-fa660d0cd@sha256:78be67…02ff`
   (F5). Re-check the digest at implementation. It is bumped by hand (F10).
   `defaultPodOptions.hostNetwork` is **`false` in the base values** and `true`
   only in the consumer overlay after the claim (decision 6). With `true`, the
   chart sets `dnsPolicy: ClusterFirstWithHostNet` (F8): PMS resolves plex.tv
   through CoreDNS, which resolves public names. Probes: startup
   `GET /identity` (no auth, F11) with a long budget for database migrations
   on upgrade (period 10 s, 180 failures, as the official chart's example);
   liveness and readiness `GET /identity`. Env: `TZ`, and `ADVERTISE_IP` =
   `https://plex<tsSuffix>.<baseDomain>:443` (rendered through `tpl`, F8). It
   is rewritten at every start (F6), so Git owns *Custom server access URLs*.
   `PLEX_CLAIM` and `ALLOWED_NETWORKS` are **not set**. An unset
   `ALLOWED_NETWORKS` does not clear an old `allowedNetworks` value on the PVC
   (F6), so the claim check in decision 6 reads it.
   **Claim guard.** An init container `claim-guard` (same image) reads
   `Preferences.xml` on `/config` and exits non-zero when
   `PLEX_REQUIRE_CLAIMED` is `"true"` and the file has no `PlexOnlineToken`
   attribute. It prints only whether the attribute exists, never its value.
   The base sets `PLEX_REQUIRE_CLAIMED: "false"`; the overlay sets `"true"`
   together with `hostNetwork: true`. A host-network pod on an empty or lost
   `/config` therefore stays in `Init` (visible in Argo) instead of offering
   an unclaimed server to the LAN. A token on disk does not prove it is still
   valid; the claim check in decision 6 does. PMS runs as
   the image's `plex` user, started by root s6 (F5). Resource requests and
   limits are set at implementation, sized for the 2 vCPU workers (F9).
4. **Storage.** `persistence.config`: `persistentVolumeClaim`, `local-path`,
   RWO, mounted at `/config`, annotation `Delete=false,Prune=false` (as
   Jellyfin). The size is set at implementation (it holds metadata and
   thumbnails, F5). It is never on NFS, because SQLite needs file locks (F5),
   and the one-URI rule does not apply (no PostgreSQL).
   `persistence.transcode`: `emptyDir` at `/transcode` with a `sizeLimit`.
   `persistence.media`: `type: nfs`, `server` and `path`, mounted through
   `advancedMounts.main.main[0]` with `path: /data/media` and `readOnly: true`
   (the Jellyfin shape, F8). It is
   the **same TrueNAS export as Jellyfin** (owner choice). `server` and `path`
   come from the consumer overlay (ADR-040, `app-plex` in `argocd_overlay_apps`)
   and stay empty here, so a missing overlay fails the render (F8). The
   consumer steps are the "Connecting the TrueNAS NFS export" section of
   ADR-056 (its step 6 is corrected to `persistence.media.server` / `.path` in
   the same PR); no new share is needed. The k3d profile replaces the media volume
   with the ADR-056 sample-file fixture. **No backup in v1.**
5. **Network** (owner choice A).
   - **LAN (TV path), after the claim only.** PMS listens on the node's LAN
     address, `32400/tcp` plus the GDM ports in F5. TVs find it through
     plex.tv or GDM and play locally on the free tier (F1). DLNA stays off
     (F5). *Remote Access* and *Relay* are **switched off by hand** during the
     claim (decision 6): with no router forward PMS would still try UPnP /
     NAT-PMP and the relay (F12). *Secure connections* stays `Preferred`
     (default): clients that support it use Plex's `*.plex.direct`
     certificate, and clients that do not fall back to plain HTTP on the LAN
     ([network settings](https://support.plex.tv/articles/200430283-network/)).
     T7 records which one the TV uses.
   - **Tailnet (web UI).** Terraform `kubernetes_ingress_v1.plex_tailscale`
     with class `tailscale`, host `plex<tsSuffix>`, and annotations
     `local.tailscale_ingress_annotations` merged with
     `local.homepage_annotations["plex"]`. The backend is HTTP `32400` on
     Service `app-plex`; with host networking its endpoint is the node address.
     Tailscale terminates TLS and sets `X-Forwarded-For`, so PMS treats this
     path as **remote** (F1, F11): it serves administration, music and photos,
     not free video, and it never gets the unclaimed-subnet access of F11.
     T7 confirms the remote label on the target.
   - The pod's LAN address is its node's address. The config PVC is
     `local-path`, which pins the pod to one node, so the address is stable
     until the PVC moves. PMS republishes its addresses to plex.tv at start.
6. **Claim and accounts** (Options: claim A, who may watch A, unclaimed
   window A). The order, at the first deploy and after any config PVC loss:
   1. **Phase 1 (no LAN).** The overlay leaves `hostNetwork` unset (base
      `false`) and `PLEX_REQUIRE_CLAIMED` unset (base `"false"`). Argo starts
      the pod on the pod network only; no LAN device can reach it. Residual
      exposure: pods on the same node share the pod's /24 and could reach it
      by pod IP (F11; flannel enforces no NetworkPolicy). The tailnet Ingress
      is remote to PMS (decision 5).
   2. **Claim.** The owner runs
      `kubectl -n plex port-forward deploy/app-plex 32400:32400`, opens
      `http://127.0.0.1:32400/web`, signs in and claims the server. In the
      wizard and then in *Settings*, the owner unticks *Remote Access* and
      *Enable Relay*, and leaves *Empty trash automatically after every scan*
      off (decision 12). Nothing goes through Git.
   3. **Check.** Through the same port-forward: `/identity` shows
      `claimed="1"`; *Settings → General* shows the owner's account;
      `Preferences.xml` has `PublishServerOnPlexOnlineKey="0"`,
      `RelayEnabled="0"`, no `allowedNetworks` value and `DlnaEnabled="0"`.
   4. **Phase 2 (LAN).** One overlay commit sets
      `defaultPodOptions.hostNetwork: true` and `PLEX_REQUIRE_CLAIMED: "true"`.
      Argo recreates the pod with the same PVC; the guard passes.

   Before deleting the config PVC on purpose, revert the overlay to phase 1
   first. If the PVC is lost by accident, the guard holds the pod in `Init`
   until the owner reverts to phase 1 and claims again.
   PMS stores its server token in `/config/.../Preferences.xml`.
   This is the app's own credential, created at runtime and not supplied by
   us, the same as Jellyfin's database. It is not an ADR-005 exception and
   adds nothing to [secret-exceptions.md](../agents/secret-exceptions.md).
   Viewers are Plex accounts the owner shares libraries with, or Plex Home
   managed users (free tier, F4); adding a full Plex account to the Home needs
   Plex Pass and is out of scope. The owner manages them in Plex. If the token
   on the PVC leaks, the owner signs the server out in the Plex account's
   *Authorized Devices* and claims again.
7. **OIDC / Pocket ID: evaluated, not possible** (F4). There is no group, no client CR
   and no `*-oidc` Secret. Access is decided by plex.tv accounts, outside the
   lab's IdP. This ADR is the record of that exception to the Pocket ID default.
8. **Reloader (ADR-015).** The rendered workload reads **no Secret and no
   ConfigMap** (env holds only plain values; the T1 gate checks the render).
   It has no Reloader annotation, and `plex` is not added to
   `reloader.namespaces`.
9. **Cutover and rollback.** This is a new app with no legacy source, and
   Jellyfin is untouched. Rollback, in order: (1) remove `app-plex` from
   `argocd_app_enable_overrides` (or the profile) and apply; (2) wait until the
   `app-plex` Application is gone, because while it exists `selfHeal` recreates
   anything deleted by hand; (3) delete the Deployment and Service by hand
   (`preserveResourcesOnDeletion`, as in ADR-056 decision 9); (4) check that
   `32400` on the node no longer answers. The namespace and the PVC stay while
   `plex_enabled = true` and `argocd_enabled = true`. To keep the server, copy
   `/config` off the node first (`kubectl -n plex cp` from a running pod, or
   the node path of the `local-path` volume). **Irreversible:**
   `plex_enabled = false` or `argocd_enabled = false` destroys the namespace
   (the same coupling as Jellyfin's `terraform/jellyfin.tf`), and with it the config PVC
   (server identity, metadata, watch history). After that, a new deployment is
   a new server that must be claimed again (decision 6). The library on TrueNAS
   is not affected.
10. **Transcoding.** CPU only, with no `/dev/dri`. Hardware transcoding needs
    Plex Pass (F2) and a GPU on a node (F9). Both are out of scope.
11. **Cluster prerequisites** ([cluster-prereqs.md](../agents/cluster-prereqs.md)):
    the implementation PR adds rows for the `privileged` namespace labels, the
    free host ports `32400/tcp` and `32410`, `32412`, `32413`, `32414/udp` on
    every node that can run the pod, and the existing NFS client. It checks
    them on the target kubecontext.
12. **Library scans and NFS outage.** *Empty trash automatically after every
    scan* is off, so a scan while the NFS export is missing or empty only
    marks items unavailable instead of deleting their metadata
    ([library trash](https://support.plex.tv/articles/200289326-emptying-library-trash/)).
    *Scan my library periodically* is on, because FS events do not arrive
    over NFS. The owner sets both in *Settings → Library* during the claim;
    the claim check (decision 6) reads `autoEmptyTrash="0"`.
13. **Container hardening.** `allowPrivilegeEscalation: false` and
    `seccompProfile: RuntimeDefault` on both containers. The image's s6 init
    needs to switch to the `plex` user and fix `/config` ownership; T2 finds
    the smallest capability set that still starts (gate), and the values drop
    the rest. No `hostPID`, `hostIPC`, `hostPath` or privileged container:
    the `privileged` namespace label exists only for `hostNetwork`.

## Consequences

- **Free tier is LAN-only for video.** TVs and phones on the home LAN play
  video for free. Through the tailnet, from outside the home, or wherever
  detection fails (F1 lists VPNs, DNS-rebinding protection, browser privacy
  settings), video is blocked unless the admin has a Plex Pass or the viewer
  has a Plex Pass or Remote Watch Pass (F1). Music and photos
  still work. A later Plex Pass makes the tailnet path useful through the
  *LAN Networks* setting, and it is an amendment, not a redesign.
- **Plex can tighten the rules.** Plex states that "eventually all apps" will
  enforce the remote rule. LAN playback is outside that rule today; this ADR
  depends on that staying true.
- **Privileged namespace, host ports.** A pod in `plex` can use host
  namespaces. PMS ports are open to the whole home LAN (HTTP `32400`, UDP
  discovery), and Talos runs no host firewall rule here (T6 checks). Only Plex
  runs in this namespace; decision 13 limits what the pod itself uses.
  NetworkPolicy does not apply to host-network pods
  ([NetworkPolicy](https://kubernetes.io/docs/concepts/services-networking/network-policies/#networkpolicy-and-hostnetwork-pods)),
  and the PMS process can reach loopback services of its node.
- **An unclaimed server is an admin console for its subnet** (F11). Phase 1
  keeps it off the LAN and the guard keeps a lost `/config` off the LAN
  (decision 6). Same-node pods can still reach a phase-1 pod by IP before
  the claim; the window is the minutes between the first sync and the claim.
  After the claim, every LAN client must sign in.
- **NodePort collision.** `32400–32469` is inside the default NodePort range.
  A future NodePort Service on one of those numbers would capture PMS traffic
  on every node (kube-proxy). T6 checks this, and the cluster-prereqs row says
  so.
- **External identity and control plane.** Login, sharing and remote rules
  depend on plex.tv; PMS also sends usage data there. If plex.tv is
  unreachable, new sign-ins fail.
- **No Pocket ID.** Group membership in Pocket ID does not control Plex.
  Removing someone from the lab means removing their share in Plex.
- **Claim is manual and takes two overlay states**, at the first deploy and
  after any config PVC loss (decision 6). A lost PVC also means a new server
  identity: clients must pick the server again, and watch history kept only
  on the server is lost.
- **Node loss is an outage.** The `local-path` PVC binds the pod to one
  worker. While that node is down the pod stays `Pending`. Recovery without
  the node is a new PVC on another node: revert to phase 1, delete the PVC,
  claim again (a new server). The LAN address changes with the node.
- **NFS outage.** If the export disappears after start, the pod stays `Ready`
  while the library is unavailable (as Jellyfin, ADR-056). Decision 12 keeps
  the metadata; playback returns when the export does.
- **`/config` size is not limited.** `local-path` ignores the PVC size
  ([local-path-provisioner](https://github.com/rancher/local-path-provisioner)),
  and `/config` (metadata, thumbnails) shares the node disk with other
  `local-path` volumes. *Generate video preview thumbnails* stays off to keep
  it small.
- **Two media servers.** Jellyfin and Plex scan the same read-only export
  separately and keep their own metadata, users and history.
- **Single replica, SQLite, `Recreate`.** No HA; each update has a short
  outage.
- **LAN traffic may be plain HTTP.** With *Secure connections* `Preferred`,
  a TV that cannot use the `*.plex.direct` certificate talks HTTP on the LAN
  (decision 5).
- **Weak CPU transcoding** on 2 vCPU workers (F9). TVs are expected to direct
  play. Any transcode is best-effort.
- **No backup in v1.**

## Amendment (2026-12-26): revoked claim token

Found while reviewing PR #16. A claim is only as good as the token on `/config`.
If plex.tv revokes the server token (sign-out of the server, password change
with sign-out everywhere), PMS deletes the token and the server becomes
unclaimed while the pod keeps running on the LAN (phase 2). The `claim-guard`
check runs only at pod start, so it does not see this. Nothing has been tested
against a real revoked token; the steps below are proposed.

- **Until the mitigation is merged (interim, owner).** Before any server
  sign-out or password change, switch the overlay back to phase 1 (remove
  `hostNetwork`, set `PLEX_REQUIRE_CLAIMED` to `"false"`) and sync. Then sign out.
- **Proposed mitigation.** Add a liveness check that fails when `/config` holds
  no server token, or when `GET /identity` on the pod's `127.0.0.1:32400` lacks
  `claimed="1"` and `/:/prefs` answers without a token. When it fails the kubelet
  restarts the container. A container restart does not re-run init containers,
  so the main container runs the guard script before `/init`; the restarted
  container then stops at the guard (`CrashLoopBackOff`) and does not answer on
  the LAN again. Exposure is the time between the revocation and the next
  failed probe, not until the next manual restart.
- **Gate T10 (before the mitigation is accepted).** With a real test account:
  revoke the server token; confirm `/identity` shows `claimed="0"`; confirm the
  liveness check fails within its period; confirm the restarted container stops
  at the claim guard and `32400` does not answer. Record the probe period and
  the measured window.

## Test plan

Prove the render and start on the reused k3d sandbox with
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md).
k3d has the PodSecurity admission plugin but no namespace labels for it, and
no TV on its network, so the LAN path is verified on the target cluster
(T5–T7). Every LAN check addresses PMS **by IP**: a host name hides the
unclaimed access of F11.

- **T1.** `helm template` (`app-template` 4.6.2, release `app-plex`), in both
  overlay states. Phase 1: `hostNetwork` absent or `false`,
  `PLEX_REQUIRE_CLAIMED: "false"`. Phase 2: `hostNetwork: true`,
  `dnsPolicy: ClusterFirstWithHostNet`, `PLEX_REQUIRE_CLAIMED: "true"`. Both:
  Service `app-plex:32400`; `Recreate`; no ServiceAccount token; startup,
  liveness and readiness `GET /identity`; the media mount `readOnly: true`
  at `/data/media` with `server`/`path` filled; **no `secretKeyRef`,
  `envFrom`, Secret or ConfigMap volume** (decision 8); `ADVERTISE_IP` with the
  real `tsSuffix`/`baseDomain` (regression for `tpl`, F8). An empty NFS value
  **fails** the render.
- **T2.** k3d, phase 1: the pod is `Ready`; `curl http://<pod IP>:32400/identity`
  answers without a token. `Preferences.xml` holds the `customConnections`
  value after a restart, and after a value change plus a restart it holds the
  new value (F6). Decision 13: the pod starts with the final capability set;
  record the set.
- **T3.** k3d: the claim through `kubectl port-forward` to `127.0.0.1:32400/web`
  works with a test or owner account; the decision 6 check passes
  (`claimed="1"`, `PublishServerOnPlexOnlineKey="0"`, `RelayEnabled="0"`,
  `autoEmptyTrash="0"`, no `allowedNetworks`, `DlnaEnabled="0"`). The server
  appears on `app.plex.tv`. Keep the claim for T8.
- **T4.** Gating: with `plex_enabled = false` there is no namespace and no
  Ingress. With the row disabled, no Deployment is rendered. The
  `check-homepage-*` scripts pass, and `check-reloader-namespaces.sh` is unchanged.
- **T5.** Target cluster: a server-side dry-run of a **Pod** built from the
  rendered phase-2 `spec.template` is admitted in `plex` (the `privileged`
  labels work) and refused in a `baseline` namespace (F9). A Deployment
  dry-run proves nothing here.
- **T6.** Target cluster: no NodePort in `32400–32469`. Phase 1: from a LAN
  host, `32400/tcp` on every node does not answer. After the claim, phase 2,
  from a LAN host by node IP: `/identity` shows `claimed="1"`, `/:/prefs`
  without a token answers `401`; on other nodes `32400` does not answer. The
  router shows no UPnP / NAT-PMP mapping for PMS.
- **T7.** Target cluster, owner with a real TV on the home LAN: the TV app finds
  the server and direct plays a sample file. The PMS dashboard shows the
  session as **local** (the F1 gate). Record the TV model, whether it used
  HTTPS or HTTP, and *Local* and *Direct Play* separately. One CPU transcode
  is tried and its result recorded. Over the tailnet Ingress, the web UI loads,
  the session shows as remote and video shows the remote restriction
  (expected, Consequences).
- **T8.** k3d: guard. Phase 2 values on an empty `/config` (new PVC) leave the
  pod in `Init` with the guard's message and no PMS listening. Rollback
  steps 1–4 of decision 9 leave the PVC and the namespace, and the
  Application does not come back. A restarted pod keeps the claim, with no new
  claim needed. Unclaim the test server after T8.
- **T9.** Target cluster: the NFS export is made unavailable for a short time
  and restored. The library items come back with their metadata; nothing is
  emptied from the trash (decision 12).
