# Forgejo runbook

[ADR-043](../decisions/ADR-043-forgejo-deploy.md) · spec
[2026-12-07](../superpowers/specs/2026-12-07-forgejo-implementation-design.md).
Never print secret values (passwords, tokens, keys, DSNs, dump contents).

## What runs where

| Piece | Owner | Where |
| --- | --- | --- |
| ConfigMap `forgejo-public`, Tailscale Ingress, Secrets `forgejo-s3`, `forgejo-backup-s3` (Garage only), buckets | Terraform | `terraform/forgejo.tf`, `object_storage_buckets` |
| Pocket ID client + group, Secret `forgejo-oidc` | pocket-id-operator CRs (ADR-037) | `helm/charts/pocket-id-clients` |
| Database `forgejo`, role + password Secret | Argo `app-forgejo-database` | `argocd/forgejo/`, role in `argocd/platform/cnpg-cluster/values.yaml` |
| Deployment, Services, PVC `forgejo-data`, CronJob `forgejo-backup`, SopsSecrets `forgejo-db` and `forgejo-admin` | Argo `app-forgejo` (chart `forgejo` 17.3.3) | `argocd/apps/forgejo/` |
| GitHub push-mirror of the real `vymarkov/dotfiles` | owner | see [Mirror to GitHub](#mirror-to-github-owner) |

## Enable / disable

- k3d: `forgejo_enabled = true` is a literal in `examples/complete/main.tf`; `app-forgejo` is
  on in `argocd/config/features.k3d.yaml` with `values-k3d.yaml`. The backup is **off** on k3d
  (owner decision 2026-12-07): `forgejo_backup_enabled = false`, no `values-backup.yaml` in the
  overlay. `app-forgejo-database` is on in the base `features.yaml` (an empty database and
  role exist on prod too).
- Restore drill on k3d: on a branch, add `values-backup.yaml` to the `app-forgejo` entry in
  `features.k3d.yaml`, and in the sandbox state checkout set the flag with a gitignored
  override (`examples/complete/forgejo_backup_override.tf`:
  `module "k8s" { forgejo_backup_enabled = true }`). Remove both afterwards.
- Prod: S3 comes from the Terraform variables `forgejo_s3_endpoint` (e.g.
  `https://<account>.r2.cloudflarestorage.com`; `https` turns TLS on), `forgejo_s3_region`
  (default `auto`), `forgejo_s3_access_key_id`, `forgejo_s3_secret_access_key` (in the
  cluster's encrypted tfvars); the buckets must already exist. Then `forgejo_enabled = true`,
  then `app-forgejo` `enabled: "true"` in `features.prod.yaml` **without** `values-k3d.yaml`
  (`ALLOW_LOCALNETWORKS` is a k3d test setting).
- Per-cluster values that must not be in this public repo (admin e-mail, StorageClass,
  resources): the cluster's private overlay (ADR-040), file `overlay/app-forgejo.yaml` with
  `app-forgejo` in `argocd_overlay_apps`, for example:

  ```yaml
  gitea:
    admin:
      email: <real address>
  persistence:
    storageClass: <class>
  ```

  No secrets there either (ADR-005).
- Disable: turn the overlay row off (the PVC is kept: `Delete=false,Prune=false`), then
  `forgejo_enabled = false`.

## Login

Everyone signs in with Pocket ID (group `forgejo-users`); the first login creates the
account. Local registration is closed. `forgejo-admin` (password in SopsSecret
`forgejo-admin`) is the break-glass local admin. The OAuth source is named `pocket-id`:
renaming it breaks the callback URL and existing logins.

## Backups

Daily 03:45 UTC, CronJob `forgejo-backup` writes, under `s3://$BUCKET/dump/`
(`BUCKET=forgejo-k3d-backup` on k3d), a set sharing one timestamp `<TS>`
(`YYYYMMDDTHHMMSSZ`), each with a `.sha256`, and keeps the newest 14 sets:

- `forgejo-<TS>.tar.gz`: `forgejo dump` (repositories, the S3 objects such as LFS and
  attachments, `app.ini`, and Forgejo's own `forgejo-db.sql`).
- `forgejo-<TS>.pgdump`: `pg_dump --format=custom` of the same database.

Findings behind this split (k3d, 2026-12-07):

- `forgejo dump` **does** include the S3 objects (`data/lfs/…`, `data/attachments/…`),
  so the data bucket needs no separate copy.
- Its `forgejo-db.sql` cannot be replayed with `psql`: tables are written alphabetically
  and `access_token_resource_repo` (foreign key to `repository`) comes before its parent.
  A two-pass replay "works" but silently doubles rows of tables without a unique key
  (`forgejo_sem_ver`). Restores use the `.pgdump`; the SQL stays in the tar.gz as a
  fallback for reading.
- `app.ini` in the archive holds `SECRET_KEY`, the database password and the S3 keys.
  The restore needs the key (2FA and OIDC secrets in the database are encrypted with it),
  so treat the backup bucket as secret-bearing.
- The CNPG barman backups of the shared cluster still cover the database separately.

Manual run:

```bash
kubectl -n platform-apps create job --from=cronjob/forgejo-backup forgejo-backup-manual-$(date -u +%H%M%S)
kubectl -n platform-apps wait --for=condition=complete job/<name> --timeout=300s
kubectl -n platform-apps logs job/<name> -c upload
```

The dump and the `pg_dump` run seconds apart without quiescing Forgejo; a push in that
window can leave the repositories one commit ahead of the database. Acceptable for a
homelab; for a quiet backup scale `forgejo` to 0 first (step 1 below).

## Restore (repositories + database + S3 objects of one set)

Needs a set `<TS>` from the list above (`aws s3 ls s3://$BUCKET/dump/` with the Garage
credentials, or the CronJob log).

1. Stop the app. Argo self-heal returns a scaled-down Deployment within a minute, so pause
   the Argo application controller (nothing else reconciles meanwhile; keep the window
   short) and scale the app:

   ```bash
   kubectl -n argocd scale statefulset/argocd-application-controller --replicas=0
   kubectl -n argocd wait --for=delete pod/argocd-application-controller-0 --timeout=90s
   kubectl -n platform-apps scale deploy/forgejo --replicas=0
   kubectl -n platform-apps wait --for=delete pod -l app.kubernetes.io/instance=app-forgejo --timeout=120s
   ```

2. Empty the database (primary pod, peer auth, no password):

   ```bash
   kubectl -n postgresql exec postgresql-1 -c postgres -- psql -U postgres \
     -c 'DROP DATABASE forgejo WITH (FORCE)' -c 'CREATE DATABASE forgejo OWNER forgejo'
   ```

3. Run the restore Job with the timestamp filled in (it wipes the PVC, unpacks the
   repositories and local data, `pg_restore`s the database, and puts the S3 objects
   back into the data bucket; the data bucket should be empty or hold only older
   objects):

   ```bash
   sed 's/"PICK_ME"/"<TS>"/' docs/runbooks/forgejo-restore-job.yaml | kubectl -n platform-apps apply -f -
   kubectl -n platform-apps wait --for=condition=complete job/forgejo-restore --timeout=300s
   kubectl -n platform-apps logs job/forgejo-restore -c database
   ```

4. Resume Argo, which scales Forgejo back to 1 and starts it on the restored `app.ini`;
   delete the Job:

   ```bash
   kubectl -n argocd scale statefulset/argocd-application-controller --replicas=1
   kubectl -n platform-apps delete job forgejo-restore
   ```

5. Check: sign in with Pocket ID; `git clone` a repository and `git lfs pull`; open an issue
   with an attachment.

Restore drill on k3d (2026-12-07, set `20261207T040127Z`): seed (2 users, 2 repositories,
1 issue with a 100 KiB attachment, one 256 KiB LFS object, 1 push-mirror), backup, one
extra commit and issue, then DROP of the database, an emptied PVC and an emptied data
bucket, then the steps above. Result: row counts equal, HEAD back to the seeded commit,
the extra commit and issue gone, LFS and attachment hashes equal, SSO login works, the
push-mirror still pushes.

## Mirror to GitHub (owner)

Forgejo's built-in push-mirror (repository → Settings → Mirror settings) pushes
`vymarkov/dotfiles` to GitHub over HTTPS with a token (owner decision 2026-12-07). It
**force-pushes**; the mirror target must not hold other work. Create a GitHub fine-grained
token with Contents write on that one repository, read it with `read -rs`, and create the
mirror once in the UI (token as the password) or through the API:

```bash
read -rs GH_TOKEN
curl -s -X POST -H "Authorization: token $FORGEJO_TOKEN" -H 'Content-Type: application/json' \
  -d "$(printf '{"remote_address":"https://github.com/vymarkov/dotfiles.git","remote_username":"<github user>","remote_password":"%s","interval":"8h0m0s","sync_on_commit":true}' "$GH_TOKEN")" \
  https://<forgejo host>/api/v1/repos/<owner>/dotfiles/push_mirrors
unset GH_TOKEN
```

The token lives only in Forgejo's database (encrypted with `SECRET_KEY`; a restore brings
the mirror back). Fine-grained tokens expire: before expiry, create a new token and update the
mirror's password in the UI. Alternative not chosen: an SSH push-mirror ("Use SSH
authentication"), where Forgejo generates an Ed25519 key to add as a GitHub deploy key; no
token to rotate, but LFS objects are not mirrored over SSH and it can only be chosen when
the mirror is created.

## Prod enablement checklist (owner)

1. **R2** ([ADR-043 OQ1](../decisions/ADR-043-forgejo-deploy.md)): the S3 storage type is
   documented as tested only with MinIO and Garage v0.8.2. Prove R2 with real keys in a
   disposable check (upload and read back an LFS object and an attachment) before
   pointing `forgejo-s3` at it.
2. **StorageClass** for `forgejo-data` (k3d uses `local-path`, reclaim `Delete`; the PVC
   keeps `helm.sh/resource-policy: keep` and the Argo sync options).
3. Create the R2 buckets `forgejo-prod-data` and `forgejo-prod-backup` and one R2 token for
   both; set `forgejo_s3_endpoint`, `forgejo_s3_access_key_id`,
   `forgejo_s3_secret_access_key`, `forgejo_data_bucket`, `forgejo_backup_bucket` in the
   prod tfvars (Terraform then writes `forgejo-s3` and `forgejo-backup-s3`).
4. Terraform `forgejo_enabled` and `forgejo_backup_enabled`, then the `app-forgejo` row in
   `features.prod.yaml` with `values-backup.yaml` only; admin e-mail and StorageClass in the
   prod overlay (above).
5. Run a backup and the restore drill above on prod-like data before importing
   `dotfiles`.
