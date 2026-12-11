# Verdaccio (ADR-026)

Private npm registry in `platform-apps`. Workload is Argo Application
`app-verdaccio` (`helm/charts/verdaccio`). Terraform owns Secrets
`verdaccio-s3` / `verdaccio-htpasswd`, ConfigMap `verdaccio-public`, the
Tailscale Ingress and the NetworkPolicy.

## Native vs custom

| Piece | What |
| --- | --- |
| Native | Verdaccio 7.0.2 htpasswd, uplinks, package ACLs, JWT `expiresIn`, `GET /-/ping`; plugin `verdaccio-aws-s3-storage` 12.1.3 (`s3ForcePathStyle`, `dynamoTableName: none`, env substitution, default `tarballACL: private`); Reloader annotations; Argo ApplicationSet overlay `name`+`enabled`; Tailscale Ingress class; Terraform `check` warnings |
| Custom | Own Helm chart (official chart is PVC-oriented and has no S3 plugin); own image (plugin not in upstream image); `wait-s3` initContainer (plugin `init()` wipe window); restore Job (two-phase, not in the chart) |

## Enable (k3d)

1. `verdaccio_enabled = true` in `examples/complete` (Secrets first).
2. Overlay `argocd/config/features.k3d.yaml` sets `app-verdaccio` `enabled: "true"`.
3. Image pin is the GHCR manifest list (linux/amd64) on
   `ghcr.io/vymarkov/homelab/verdaccio:sha-51e5282`
   (`sha256:e0e823b05384d132cbacceec821a0cdfb4d8e3cc562397e71c703d81da8fc636`,
   also tagged `7.0.2-s3`). The package is private; the cluster needs an
   imagePullSecret to pull it. Do not change package visibility from this
   runbook.
4. Prod stays off: `features.prod.yaml` is `[]`. Do not enable prod from this
   runbook; the owner's S3 keys then overlay, owner only.

## Soft-stop / rollback (workload)

Do **not** `kubectl scale` while Argo still manages the Application
(selfHeal restores `replicas: 1`).

1. Overlay `app-verdaccio` `enabled: "false"` on the branch Argo tracks.
   Wait until `kubectl -n argocd get application app-verdaccio` is NotFound
   **and** `kubectl -n platform-apps get deploy verdaccio` still exists.
2. `kubectl -n platform-apps scale deploy/verdaccio --replicas=0`.
3. Restore `db.json` with [verdaccio-restore-job.yaml](verdaccio-restore-job.yaml)
   (below).
4. Overlay back to `"true"`. Argo adopts the Deployment.

Full removal: `kubectl -n platform-apps delete deploy,svc,cm,sa -l app.kubernetes.io/name=verdaccio`,
then Terraform `verdaccio_enabled = false`.

## Restore Job (two-phase)

Job name is fixed: `verdaccio-restore-db`. Delete it before phase 2.
POSIX `/bin/sh -c`. Never print `.secret`.

Record `EXPECTED_SECRET_SHA8` from the `secret_sha256_8` column that **phase 1
prints**. Use that value as-is for phase 2. Do not re-hash with `jq`,
`sha256sum`, or any other local formula — those disagree with the Job
(newline vs no newline) and phase 2 will refuse. Keep the value in local
notes, not Git.

1. `PHASE=1` (default): print the table, exit 0, no overwrite.
2. `kubectl -n platform-apps delete job verdaccio-restore-db`
3. `PHASE=2` requires `PICK` starting with `verdaccio-backup/` and
   `EXPECTED_SECRET_SHA8`. Fails if either is unset, if `PICK` is not under
   that prefix, if `secret_sha256_8` differs, if `list|length` is 0, or if
   the object is INVALID JSON. Skip the pre-restore copy **only** on exit
   254 and a `(404)`/`(NoSuchKey)` HeadObject error.

Apply: `kubectl -n platform-apps apply -f docs/runbooks/verdaccio-restore-job.yaml`
after patching `PHASE` / `PICK` / `EXPECTED_SECRET_SHA8` for phase 2.

`wait-s3` fail-closed (not a restore): if `verdaccio-s3-db.json` is 404 but
`verdaccio/` or `verdaccio-backup/` already has objects, the initContainer
exits non-zero and does not seed. Investigate S3; do not delete prefixes.
