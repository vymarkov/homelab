# ADR-056 rollout — Jellyfin with NFS media and Pocket ID SSO

- ADR: [ADR-056](../decisions/ADR-056-jellyfin.md) (Accepted, owner, 2026-12-24)
- Implementation PR: [PR #14](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/14)
  (draft)
- Target release: pending until a tag is published.

## Scope

A new optional app, **off by default**. No breaking change, no data migration,
no downtime for other apps.

- **Starting point:** any module release that has ADR-037 applied (Pocket ID
  operator healthy) and ADR-040 (consumer overlay values).
- **Target:** module revision `<TAG>` (the release that contains this PR).
- **Every consumer with Argo CD** gets an empty namespace `jellyfin` and a
  Reloader Role in it, also when Jellyfin stays off. `platform-reloader` can
  fail its first sync until the namespace exists; refresh it once.

## Prerequisites

- Pocket ID and `platform-pocket-id-operator` are Healthy.
- The TrueNAS NFS export, and the read-only and read-write mount checks from the
  ADR section
  [Connecting the TrueNAS NFS export](../decisions/ADR-056-jellyfin.md#connecting-the-truenas-nfs-export),
  on every node that can run the pod (NFS client installed, TCP 2049 open).
- `fs.inotify.max_user_instances` on those nodes has room to spare. Jellyfin
  crashes at start when the limit is used up.
- The pod can reach `github.com` for the first plugin download.
- StorageClass `local-path`.
- One new Tailscale certificate
  ([tailscale-certificates.md](../agents/tailscale-certificates.md)).
- SSO accounts are keyed by the Pocket ID user id (`sub`), not by name
  (ADR-056 Amendment 2026-12-25): a user's first login creates an account
  named with that UUID; the administrator renames it and grants libraries.
- **Do not use the "Link account" button** (`/SSOViews/linking`). It is broken in
  plugin v5.1.1: it links nothing and signs the browser in as a new account.

Placeholders: `<CONSUMER_ROOT>` (your Terraform root module), `<TAG>`,
`<truenas-ip>`, `<pool>`, `<env>`, `<tailnet>`.

## Upgrade

Run Terraform from `<CONSUMER_ROOT>`, never from this repository's `terraform/`.

1. In the overlay repository, add
   `<argocd_overlay_path>/app-jellyfin.yaml`. Without it the sync fails with
   `server not set`.

   ```yaml
   persistence:
     media:
       server: <truenas-ip>
       path: /mnt/<pool>/media
   ```

2. Bump the module to `<TAG>` (module `source` ref and `argocd_code_revision`).
   Add `"app-jellyfin"` to `argocd_overlay_apps` and
   `argocd_app_enable_overrides`. Leave `jellyfin_enabled = false`.

   ```bash
   terraform init -upgrade
   terraform plan -out=jellyfin-1.plan
   ```

   Expect for Jellyfin: one add (`kubernetes_namespace_v1.jellyfin`) and the
   `argocd_root` change. Other changes come from the rest of the release; review
   them. Stop on any replace or destroy of an Ingress or namespace.

   ```bash
   terraform apply jellyfin-1.plan
   kubectl -n argocd get application app-jellyfin platform-reloader
   ```

3. Finish the setup wizard **before the app has a URL**. It is unauthenticated.

   ```bash
   kubectl -n jellyfin port-forward svc/app-jellyfin 8096:8096
   # in another shell; repeat until it lists pocket-id (Ready is not enough)
   curl -s http://localhost:8096/sso/OID/GetNames
   ```

   Open `http://localhost:8096`, create the administrator **`jf-admin`** (not the
   suggested `root`) and a Movies library on `/media`.

4. Set `jellyfin_enabled = true`.

   ```bash
   terraform plan -out=jellyfin-2.plan   # one add: the Ingress; nothing replaced or destroyed
   terraform apply jellyfin-2.plan
   ```

5. Add users to `jellyfin-users` in Pocket ID. After each first login, rename
   the UUID-named account to a readable name and grant libraries in Jellyfin:
   a new SSO account sees none and is named with the user's Pocket ID id. Set
   a scheduled library
   scan, because inotify does not see changes made on the NFS server. The SSO
   login URL is
   `https://jellyfin-<env>.<tailnet>.ts.net/sso/OID/start/pocket-id` (production
   has no `-<env>`).

**Keeping an existing Jellyfin account.** Instead of the new UUID account, an
administrator can link the existing one before the user's first SSO login:

1. The user opens `.../sso/OID/start/pocket-id?isLinking=true` in a browser that
   is not signed in to Jellyfin, with `POST /sso/OID/Auth/pocket-id` blocked
   (developer tools request blocking), and signs in to Pocket ID.
2. Within a few minutes, and before any pod restart, the administrator sends that
   blocked request's JSON body to
   `POST /sso/OID/Link/pocket-id/<jellyfin user id>` with an administrator token.
   Expect `204`.

The body is a one-time login secret: do not store or share it beyond this step.
The k3d proof captured the request with a script, not with developer tools.

## Verification

| Stage | Check | Stop when |
|---|---|---|
| After step 2 | `app-jellyfin` Synced/Healthy | pod stays `ContainerCreating` with `mount.nfs` errors, or `CreateContainerConfigError` |
| Step 3 | As `jf-admin`: Dashboard > Plugins shows `SSO-Auth` 5.1.1.0 Active; `GetNames` returns `["pocket-id"]` | plugin missing or `Malfunctioned` (`/health` stays 200, so it is not proof) |
| Step 4 | `curl https://jellyfin-<env>.<tailnet>.ts.net/health` | `429` in the `ts-jellyfin` proxy log: wait for its "retry after" |
| Step 5 | A `jellyfin-users` member signs in through Pocket ID; a non-member is refused; a restart keeps the same Jellyfin account; after a rename in Pocket ID the user still gets their own account | a member lands in another account or signs in as `jf-admin` |
| NFS (consumer only) | The export is read-only from a node; a scan sees the files; a new file on TrueNAS appears after the scheduled scan; the app recovers after a NAS outage; inotify limits are enough | any of these fails |

**Proof so far.** The k3d evidence on the PR lists what ran and what did not.
It used two generated sample films instead of NFS, so the real mount (ADR test
T9) is untested by this PR.

**k3d note.** A new sandbox Ingress also registers a new Let's Encrypt account,
capped per egress IP. On a `429`, follow the rules in
[tailscale-certificates.md](../agents/tailscale-certificates.md); do not delete
or recreate the proxy.

## Recovery

In this order (ADR decision 9):

1. `jellyfin_enabled = false`, apply. This removes the Ingress only.
2. Remove `"app-jellyfin"` from `argocd_app_enable_overrides`, apply.
3. Delete the Deployment and Service by hand; Argo CD keeps them.

   ```bash
   kubectl -n jellyfin delete deployment app-jellyfin
   kubectl -n jellyfin delete service app-jellyfin
   ```

**Do not delete the namespace.** That deletes the config PVC and, through the
operator finalizer, the Pocket ID client and group.

- **Lost config PVC:** users, watch history and SSO links are gone (no backup in
  v1). Redo steps 3 and 5 at once, then rescan and re-link. The media is not
  affected.
- **Corrupt `SSO-Auth.xml`:** the pod stops on purpose and leaves the file.
  Restore it, or delete it and lose the SSO links.
- **Plugin or image upgrades** are manual pin changes. Copy `/config` first: a
  Jellyfin database migration cannot be undone by a downgrade.
