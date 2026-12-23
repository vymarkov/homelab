# Vaultwarden runbook

[ADR-041](../decisions/ADR-041-bitwarden-vaultwarden.md) · spec
[2026-12-06](../superpowers/specs/2026-12-06-vaultwarden-implementation-design.md).
Never print secret values (passwords, tokens, keys, DSNs, dump contents).

## What runs where

| Piece | Owner | Where |
| --- | --- | --- |
| Namespace `vaultwarden`, ConfigMap `vaultwarden-public`, Tailscale Ingress, Secret `vaultwarden-backup-s3` (Garage only) | Terraform | `terraform/vaultwarden.tf` |
| Pocket ID client + group, Secret `vaultwarden-oidc` | pocket-id-operator CRs (ADR-037) | `helm/charts/pocket-id-clients` |
| Database `vaultwarden`, role + password Secret | Argo `app-vaultwarden-database` | `argocd/vaultwarden/`, role in `argocd/platform/cnpg-cluster/values.yaml` |
| Deployment, Service, PVC `app-vaultwarden`, CronJob `app-vaultwarden-backup`, Secret `vaultwarden-db` | Argo `app-vaultwarden` | `argocd/apps/vaultwarden/` |
| Optional `vaultwarden-admin` (`ADMIN_TOKEN`), `vaultwarden-smtp` | owner | create by hand / SopsSecret before prod if wanted |

## Enable / disable

- k3d: `vaultwarden_enabled = true` in `examples/complete/main.tf` and
  `app-vaultwarden` on in `argocd/config/features.k3d.yaml` (both default).
- Prod: Terraform `vaultwarden_enabled = true` first, then `app-vaultwarden`
  `enabled: "true"` in `features.prod.yaml`. Without Garage on prod, create
  Secret `vaultwarden-backup-s3` yourself (keys in
  [secret-exceptions](../agents/secret-exceptions.md)).
- Disable: turn the overlay row off (the PVC is kept: `Delete=false,Prune=false`),
  then `vaultwarden_enabled = false`.

## Backups

1. **Database**: CNPG barman base backups + WAL of the shared cluster
   (k3d: `s3://cnpg/cluster/postgresql` on Garage). Nothing Vaultwarden-specific.
2. **Files** (`/data`: attachments, sends, `rsa_key.pem`; `icon_cache/` and
   `tmp/` excluded): CronJob `app-vaultwarden-backup`, daily 03:30 UTC, writes
   `s3://$BUCKET/data/<UTC>.tar.gz` and `<UTC>.tar.gz.sha256`
   (`BUCKET=vaultwarden-backup`), keeps the newest 14.

Manual run:

```bash
kubectl -n vaultwarden create job --from=cronjob/app-vaultwarden-backup vw-backup-$(date -u +%Y%m%dt%H%M%S)
kubectl -n vaultwarden wait --for=condition=complete job/<name> --timeout=300s
kubectl -n vaultwarden logs job/<name> -c upload
```

## Restore (database + files to one point in time)

Rows and files must match: restore the database to the time of the `/data`
archive you restore (the archive name is its UTC time).

0. Pick the archive (`aws s3 ls s3://vaultwarden-backup/data/` with the Garage
   credentials, or the CronJob log). `TARGET_TIME` = its time, e.g.
   `20261206T193000Z` → `2026-12-06 19:30:00+00`.
1. Stop the app. Argo self-heal brings a scaled-down Deployment back within
   a minute, and the ApplicationSet restores a disabled `automated` policy,
   so neither works. Pause the Argo application controller instead (nothing
   else reconciles meanwhile; keep the window short) and scale the app:

   ```bash
   kubectl -n argocd scale statefulset/argocd-application-controller --replicas=0
   kubectl -n argocd wait --for=delete pod/argocd-application-controller-0 --timeout=90s
   kubectl -n vaultwarden scale deploy/app-vaultwarden --replicas=0
   kubectl -n vaultwarden wait --for=delete pod -l app.kubernetes.io/controller=main --timeout=90s
   ```

   On a cluster where Argo runs in HA, scale every controller replica. The
   alternative that survives a longer maintenance window is a Git change:
   `autoSync: "false"` for `app-vaultwarden` in the overlay, merged first.
2. Side cluster from the object store (never writes back):

   ```bash
   kubectl create namespace vaultwarden-restore
   kubectl -n postgresql get secret postgresql-s3-backup -o json \
     | jq '{apiVersion, kind, type, data, metadata: {name: .metadata.name, namespace: "vaultwarden-restore"}}' \
     | kubectl apply -f -
   sed 's/TARGET_TIME/2026-12-06 19:30:00+00/' docs/runbooks/vaultwarden-restore-db-cluster.yaml | kubectl apply -f -
   kubectl -n vaultwarden-restore wait cluster/vw-restore --for=condition=Ready --timeout=900s
   ```

3. Copy the database across (stream, no file on disk, `--no-owner --role=vaultwarden`):

   ```bash
   kubectl -n vaultwarden-restore exec vw-restore-1 -c postgres -- pg_dump -Fc -d vaultwarden \
     | kubectl -n postgresql exec -i postgresql-1 -c postgres -- \
         pg_restore -d vaultwarden --clean --if-exists --no-owner --role=vaultwarden --exit-on-error
   ```

   On a multi-instance cluster run the restore on the primary
   (`kubectl -n postgresql get cluster postgresql -o jsonpath='{.status.currentPrimary}'`).
4. Files: set `PICK` (both places) in
   [vaultwarden-restore-data-job.yaml](vaultwarden-restore-data-job.yaml), apply,
   wait for `complete`, read the log, delete the Job.
5. Clean up and start:

   ```bash
   kubectl delete namespace vaultwarden-restore
   kubectl -n vaultwarden scale deploy/app-vaultwarden --replicas=1
   kubectl -n argocd scale statefulset/argocd-application-controller --replicas=1
   kubectl -n vaultwarden rollout status deploy/app-vaultwarden
   ```

   Argo must return to Synced/Healthy with no diff. Check a login via SSO and
   that the items are there (and an attachment downloads, if there are any).

## First SSO login of a new user

SSO only proves identity; the account needs a master password that decrypts
the vault (Vaultwarden cannot reset it). In the web vault use the **Use
single sign-on** button on the login page (it passes Vaultwarden's built-in
identifier). A hand-typed identifier such as `vw` makes the client ask the
server for a non-existent organization (`/api/organizations/vw/policies/master-password`
→ 401) and fall back to the login page without ever asking for the password.
Users must be in group `vaultwarden-users` and have a verified e-mail.

## Rollback

Per ADR-041: turn the row off, keep the PVC and the database, export vaults
from the clients first if Vaultwarden is being retired.

## Offline pack (owner, names only)

Keep outside the cluster, never in Git: SOPS age key, Tailscale OAuth client,
Pocket ID first-admin passkey, Vaultwarden `ADMIN_TOKEN` (if set), each
user's Bitwarden master password (Vaultwarden cannot reset it: SSO only
unlocks the account, the master password decrypts the vault).

## Restore drills

| Date (UTC) | Where | DB target | Archive | Result |
| --- | --- | --- | --- | --- |
| 2026-12-06 | k3d `homelab-sandbox-103` | PITR to `2026-12-06 20:46:46+00` (side cluster `vw-restore`) | `20261206T204646Z.tar.gz` | **Passed**: one login item + master password set by the test user; DB, `/data` wiped (database dropped and recreated empty, PVC emptied) and restored per this runbook; item present and decryptable with the master password, `rsa_key.pem` sha256 unchanged, `/alive` 200, SSO login works, Argo Synced/Healthy. Not covered (owner decision): attachments, Sends, an "after backup" item. |
