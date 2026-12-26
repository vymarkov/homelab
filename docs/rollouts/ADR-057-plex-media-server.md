# ADR-057 rollout — Plex Media Server with LAN host networking

- ADR: [ADR-057](../decisions/ADR-057-plex-media-server.md) (Accepted, owner, 2026-12-25)
- Implementation PR: [PR #16](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/16)
- Target release: pending until a tag is published.

## Scope

A new optional app, **off by default**, beside Jellyfin on the same NFS export. No
breaking change, no data migration, no downtime for other apps, and nothing
changes for a consumer who leaves it off.

- **Starting point:** any module release that has ADR-040 (consumer overlay
  values) and ADR-038 (`argocd_app_enable_overrides`).
- **Target:** module revision `<TAG>` (the release that contains this PR).
- **Affected:** namespace `plex` (PodSecurity `privileged`), its Tailscale
  Ingress and Homepage tile, and the Argo app `app-plex`.
- **Two phases.** The app starts on the pod network. It goes onto the home LAN
  only after you claim the server, because an unclaimed Plex server is an admin
  console for every device in its subnet.
- **Lost claim.** In phase 2 a server whose token plex.tv rejects is restarted
  and then held, off the LAN ([Recovery](#recovery)). This was tested with a fake
  token only; gate T10 is open.

## Prerequisites

- A plex.tv account for the server owner. No Plex Pass: video plays on the home
  LAN only.
- The TrueNAS NFS export and its checks, from the ADR-056 section
  [Connecting the TrueNAS NFS export](../decisions/ADR-056-jellyfin.md#connecting-the-truenas-nfs-export),
  on every node that can run the pod.
- On those nodes, `32400/tcp` and `32410`, `32412`, `32413`, `32414/udp` are
  free, and no NodePort Service uses `32400`–`32469`:

  ```bash
  kubectl get svc -A -o json | jq -r '.items[] | . as $s | (.spec.ports // [])[]
    | select((.nodePort // 0) >= 32400 and .nodePort <= 32469)
    | "\($s.metadata.namespace)/\($s.metadata.name) \(.nodePort)"'   # expect nothing
  ```

- StorageClass `local-path` with volume directories of mode `0777` (its
  default). The pod has no `DAC_OVERRIDE`.
- One new Tailscale certificate
  ([tailscale-certificates.md](../agents/tailscale-certificates.md)).
- `kubectl` access to the target cluster from the machine whose browser claims
  the server.

Placeholders: `<CONSUMER_ROOT>` (your Terraform root module), `<TAG>`,
`<truenas-ip>`, `<pool>`, `<node-ip>`, `<env>`, `<tailnet>`.

## Upgrade

Run Terraform from `<CONSUMER_ROOT>`, never from this repository's `terraform/`.

### Phase 1 — start on the pod network

1. In the overlay repository, add `<argocd_overlay_path>/app-plex.yaml`. Without
   it the sync fails with `server not set`.

   ```yaml
   persistence:
     media:
       server: <truenas-ip>
       path: /mnt/<pool>/media
   controllers:
     main:
       containers:
         main:
           env:
             TZ: <Area/City>   # optional, default Etc/UTC
   ```

2. Bump the module to `<TAG>` (module `source` ref and `argocd_code_revision`).
   Set `plex_enabled = true` and add `"app-plex"` to `argocd_overlay_apps` and
   `argocd_app_enable_overrides`.

   ```bash
   terraform init -upgrade
   terraform plan -out=plex.plan
   ```

   Expect for Plex: two adds (`kubernetes_namespace_v1.plex`,
   `kubernetes_ingress_v1.plex_tailscale`) and the `argocd_root` change. Stop on
   any replace or destroy of an Ingress or namespace.

   ```bash
   terraform apply plex.plan
   kubectl -n argocd get application app-plex     # Synced, Healthy
   kubectl -n plex get deploy app-plex -o jsonpath='{.spec.template.spec.hostNetwork}{"\n"}'   # false
   ```

### Claim

3. Forward the port and open `http://127.0.0.1:32400/web`. Use `127.0.0.1`: PMS
   gives an unclaimed server's setup to local addresses only.

   ```bash
   kubectl -n plex port-forward deploy/app-plex 32400:32400
   ```

4. Sign in and claim the server. In the setup wizard and then in *Settings*:

   - *Remote Access*: off (untick "allow me to access my media outside my home").
   - *Settings → Network*: untick **Enable Relay**.
   - *Settings → Library*: **Scan my library periodically** on; **Empty trash
     automatically after every scan** off; video preview thumbnails off.
   - Add a library on `/data/media/...`.

5. Check, with the port-forward still open. The command prints these settings
   only, never the server token.

   ```bash
   curl -s http://127.0.0.1:32400/identity          # claimed="1"
   kubectl -n plex exec deploy/app-plex -c main -- s6-setuidgid plex sh -c '
     f="/config/Library/Application Support/Plex Media Server/Preferences.xml"
     for k in PublishServerOnPlexOnlineKey RelayEnabled autoEmptyTrash DlnaEnabled allowedNetworks; do
       grep -o " $k=\"[^\"]*\"" "$f" || echo " $k not set"; done'
   ```

   Required: `PublishServerOnPlexOnlineKey="0"`, `RelayEnabled="0"`,
   `autoEmptyTrash="0"`, `DlnaEnabled` `"0"` or not set (default off),
   `allowedNetworks` not set. *Settings → General* shows your account, and the
   server appears on `app.plex.tv`. **Stop** if any of these differs.

### Phase 2 — move to the home LAN

6. Add **both** keys to the overlay file, in one commit:

   ```yaml
   defaultPodOptions:
     hostNetwork: true
   controllers:
     main:
       initContainers:
         claim-guard:
           env:
             PLEX_REQUIRE_CLAIMED: "true"
   ```

   Keep the phase 1 keys. Argo recreates the pod with the same PVC.

   ```bash
   kubectl -n plex get deploy app-plex -o jsonpath='{.spec.template.spec.hostNetwork} {.spec.template.spec.initContainers[0].env[0].value}{"\n"}'   # true true
   kubectl -n plex logs deploy/app-plex -c claim-guard   # PlexOnlineToken present
   ```

   `true false` means the guard is off: revert the commit and fix the key path.
   This one key drives the init container `claim-guard`, the same check at every
   start of the main container, and the liveness probe (the main container's
   `PLEX_REQUIRE_CLAIMED` is derived from it: do not set it separately).

   ```bash
   kubectl -n plex get deploy app-plex -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="PLEX_REQUIRE_CLAIMED")].value}{"\n"}'   # true
   ```

## Verification

| Stage | Check | Stop when |
|---|---|---|
| Before step 3 | From a LAN host, `32400/tcp` answers on no node | it answers: the pod is on the host network |
| After step 2 | PSA: a server-side dry-run of a **Pod** from the rendered phase 2 pod template is admitted in `plex` and refused in a `baseline` namespace (below) | refused in `plex` |
| After step 2 | `https://plex-<env>.<tailnet>.ts.net/identity` answers (production has no `-<env>`) | `429` in the `ts-plex` proxy log: wait for its "retry after" |
| After step 6 | From a LAN host: `curl http://<node-ip>:32400/identity` shows `claimed="1"`; `curl -o /dev/null -w '%{http_code}' 'http://<node-ip>:32400/:/prefs'` is `401`; other nodes do not answer on `32400` | `/:/prefs` answers `200` |
| After step 6 | The router shows no UPnP / NAT-PMP mapping for PMS | a mapping exists: check *Remote Access* |
| After step 6 | 5 minutes later `kubectl -n plex get pod` shows `app-plex` `1/1` with no new restarts | restarts or `CrashLoopBackOff`: see *Lost claim* under Recovery, then revert to phase 1 |
| TV | The TV app finds the server and direct plays a file; the dashboard shows the session **local**. Record TV model, HTTP or HTTPS, and whether it was Direct Play | the session is remote |
| Tailnet | The web UI loads through the Ingress; video shows the remote restriction (expected without Plex Pass) | — |
| NFS | Make the export unavailable briefly and restore it: items come back with their metadata, nothing leaves the trash on its own | metadata is gone |

The PSA dry-run, from a checkout of this repository at `<TAG>` with your overlay
file (a Deployment dry-run proves nothing: enforcement applies to Pods):

```bash
helm template app-plex app-template --repo https://bjw-s-labs.github.io/helm-charts --version 4.6.2 \
  -n plex -f argocd/apps/plex/values.yaml -f <overlay>/app-plex.yaml \
  --set global.tsSuffix=<-env or empty> --set global.baseDomain=<tailnet>.ts.net \
  --set defaultPodOptions.hostNetwork=true \
  | yq 'select(.kind == "Deployment") | {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "plex-psa-probe"}, "spec": .spec.template.spec}' \
  > plex-probe.yaml
kubectl -n plex apply --dry-run=server -f plex-probe.yaml       # created (server dry run)
kubectl -n jellyfin apply --dry-run=server -f plex-probe.yaml   # Forbidden: violates PodSecurity
```

**Proof so far.** The k3d evidence on the PR lists what ran and what did not.
k3d has no TV, no NFS and no PodSecurity labels in use, so the LAN path, the real
mount and a claim with a real account are not proven there.

## Gates the owner still runs

| Gate | What (ADR-057 test plan) | When |
|---|---|---|
| T3 | Claim with a real plex.tv account; the step 5 check; the server on `app.plex.tv`; a restarted pod keeps the claim | steps 3–5 |
| T5 | Pod dry-run on the target cluster (above) | after step 2 |
| T6 | Ports and NodePorts from a LAN host; router UPnP | before step 3 and after step 6 |
| T7 | A real TV on the home LAN | after step 6 |
| T9 | NFS outage | after step 6 |
| T10 | A really revoked token (below) | after step 6; until it passes, the mitigation is not accepted |

**T10.** Use a test account. Claim, move to phase 2, and from a LAN host watch
the node. Then remove the server in the account's *Authorized Devices*.

```bash
while sleep 1; do date -u +%T
  curl -s -m1 http://<node-ip>:32400/identity | grep -o 'claimed="."' || echo down
  curl -s -m1 -o /dev/null -w 'prefs %{http_code}\n' 'http://<node-ip>:32400/:/prefs'
done
```

Pass: `claimed="0"` appears; within about 35 s of it `32400` stops answering;
`kubectl -n plex get pod` shows `CrashLoopBackOff`, and
`kubectl -n plex logs deploy/app-plex -c main` says `claim-guard: not claimed`.
Record the time from the first `claimed="0"` to `down`, and the probe period
(10 s, 3 failures). **Stop** and revert to phase 1 if `/:/prefs` still answers
`200` a minute later: PMS then kept the token, or reacted differently from the
fake-token run. If `claimed="0"` stays with `401` and nothing restarts, the
server is closed to anonymous clients but the mitigation did not fire: record it.

## Recovery

- **Back to the pod network:** remove the phase 2 keys from the overlay.
- **Remove the app**, in this order:
  1. Remove `"app-plex"` from `argocd_app_enable_overrides` and apply.
  2. Wait until the `app-plex` Application is gone. While it exists, `selfHeal`
     recreates what you delete.
  3. `kubectl -n plex delete deployment app-plex` and
     `kubectl -n plex delete service app-plex` (Argo CD keeps them).
  4. Check that `32400` on the node no longer answers.
- **Irreversible:** `plex_enabled = false` or `argocd_enabled = false` deletes
  the namespace and with it the config PVC (server identity, metadata, watch
  history). To keep the server, copy `/config` off first
  (`kubectl -n plex cp` from a running pod). The NAS library is not affected.
- **Lost claim** (plex.tv rejects the token: the server was signed out, or a
  password change signed out devices). PMS deletes the token and keeps running
  unclaimed. In phase 2 the liveness probe (every 10 s, 3 failures) then
  restarts the container, and the start check keeps PMS from starting: the pod
  stays in `CrashLoopBackOff` with `claim-guard: not claimed` in the `main` log,
  and `32400` does not answer. On k3d with a fake token this took 25 s from the
  moment a running server dropped the token, and 35 s when it dropped it right
  after a start. A container restart does not re-run init containers, so the
  main container's start guard stops it in `CrashLoopBackOff`; a new pod (node
  reboot, rollout) stops in `Init` instead. Revert the overlay to phase 1, then
  claim again.
- **plex.tv unreachable** is not a lost claim: PMS keeps the token and `/:/prefs`
  still asks for it, so nothing restarts, although `/identity` can say
  `claimed="0"` (seen on k3d with a fake token).
- **Lost or deleted config PVC:** there is no backup in v1. The guard holds the
  host-network pod in `Init`. Revert the overlay to phase 1, then claim again
  (a new server). Before deleting the PVC on purpose, revert to phase 1 first.
- **Leaked server token, or a sign-out you plan** (including a password change
  that signs out devices): revert the overlay to phase 1 **first**, then sign the
  server out (the Plex account's *Authorized Devices*) and claim again. The probe
  above leaves the server open to the LAN for some tens of seconds, and it has
  not been tested with a really revoked token (T10).
- **Image upgrades** are manual pin changes (both containers). Copy `/config`
  first: a PMS database migration may not survive a downgrade.
