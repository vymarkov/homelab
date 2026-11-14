# DR harness: host Garage via Docker Compose

**Date:** 2026-11-11  
**Status:** Approved  
**Scope:** `examples/disaster-recovery/` only (replace host SeaweedFS/MinIO-named S3 stand-in)

## Goal

Run an S3-compatible object store for the local k3d CNPG backup/restore harness using **Docker Compose + Garage**, aligned with the in-cluster Helm chart bootstrap (`--single-node --default-bucket`), without installing Garage inside either DR k3d cluster.

## Non-goals

- In-cluster Garage / `terraform/object-storage.tf` / `examples/complete` changes
- Prod backup enablement
- Testing source-storage loss (object store remains on the worker host)
- New Just teardown recipes (CI may still tear down Compose in `always()`)
- `COMPOSE_PROJECT_NAME` overrides for parallel uniqueness

## Decisions

| Choice | Decision |
| --- | --- |
| Where | `examples/disaster-recovery/compose.yml` only |
| Bootstrap | Chart-like: `server --single-node --default-bucket` |
| Post-init | One-shot Compose service after Garage is healthy (verify/ensure bucket `cnpg`) |
| Start command | Two-step: `up -d --wait garage` then `run --rm garage-init` (no bare whole-project `up -d --wait`; no Just `object-store-up`) |
| Project name | Default only (directory / optional `name:` in compose file) |
| Naming | Full rename off MinIO/Seaweed (`GARAGE_*`, `.garage.env` / `.env`, drop `DR_S3_JSON`) |
| Reachability | Host port default `19091→3900`; CNPG uses `http://host.k3d.internal:19091` |
| Region / bucket | `garage` / `cnpg` (unchanged contract for CNPG scripts) |
| Image | Pin `dxflrs/garage` at the same tag/digest family as `helm/charts/garage` (`v2.5.0`) |

## Architecture

```text
  [worker host]
    compose: garage (:3900 S3, :3903 admin health)
             garage-init (one-shot; depends_on healthy)
         ^
         | host port 19091
  k3d-dr-source  --barman--> host.k3d.internal:19091/cnpg/<prefix>
  k3d-dr-recovery --restore--> same endpoint/prefix
```

- Unique **object prefix** remains run-id based (`k3d-dr-<run-id>/`), not Compose project name.
- Parallel CI uniqueness stays on k3d cluster names/ports; one shared host Garage stack per worker (concurrency already cancels overlapping DR workflow runs).

## Compose services

### `garage`

- Image: `dxflrs/garage:v2.5.0` (digest pin preferred, match chart when practical)
- Command: `/garage server --single-node --default-bucket`
- Config: same shape as chart `garage.toml` (replication_factor 1, sqlite, S3 `:3900`, admin `:3903`, `s3_region = "garage"`; RPC secret via env, not file)
- Env (from gitignored env file): `GARAGE_RPC_SECRET`, `GARAGE_DEFAULT_ACCESS_KEY`, `GARAGE_DEFAULT_SECRET_KEY`, `GARAGE_DEFAULT_BUCKET=cnpg`
- Volumes: meta + data (named volumes)
- Healthcheck: HTTP admin `/health` on `3903`
- Ports: `19091:3900` (S3 only published; admin stays internal to the compose network unless needed for debug)

### `garage-init` (post-init)

- `restart: "no"`
- `depends_on: garage: condition: service_healthy`
- Image: aws-cli (same pin family as chart bucket Job, e.g. `amazon/aws-cli:2.22.35`)
- Uses `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` (mirrors of Garage default keys), `AWS_DEFAULT_REGION=garage`, endpoint `http://garage:3900`
- Ensures bucket `cnpg` exists (head/create), then exits 0
- `--default-bucket` already creates the default bucket on first start; init is the readiness/proof step and handles recreate cases where the API is up but the bucket check is still required

## Credentials

- Commit `examples/disaster-recovery/.env.example` listing required variables; **never** commit real secrets.
- Runtime file is **`examples/disaster-recovery/.env`** (Compose default `env_file` / variable interpolation). Gitignore that path. DR scripts source the same file (override with `DR_GARAGE_ENV` only if tests need a temp path).
- First-boot keys are created **outside** Compose: documented one-liner for humans; CI workflow step writes `.env` before `compose up` (not a Just recipe). Changing keys after first start does not re-seed Garage (same limitation as the Helm chart).
- `.env` contains `GARAGE_RPC_SECRET`, `GARAGE_DEFAULT_ACCESS_KEY`, `GARAGE_DEFAULT_SECRET_KEY`, `GARAGE_DEFAULT_BUCKET=cnpg`, plus `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` mirrors for aws-cli init and host listing.

## Just / scripts / CI changes

- **Remove** `object-store-up` from `examples/disaster-recovery/justfile`.
- `ci-e2e` and README: first step is `docker compose -f examples/disaster-recovery/compose.yml up -d --wait` (from repo root or with correct `-f` path).
- Update `common.sh`, `enable-source-backups.sh`, `backup-now.sh`, `restore.sh`, `inventory`: Garage env/port naming; drop Seaweed S3 JSON and MinIO container assumptions.
- `.github/workflows/dr-test.yaml`: drop `MINIO_*`, `DR_MINIO_ENV`, `DR_S3_JSON`; ensure env file exists before compose up (generate in the workflow or a tiny non-Just helper if needed); `always()` tear-down uses `docker compose -f … down` (optional `-v`).
- Isolation tests: require `compose.yml`; assert no Seaweed/MinIO leftovers in the DR harness paths; keep existing GitOps in-cluster Garage assertions unchanged.

## Failure behavior

- Missing env file / required vars → Compose or scripts fail clearly before CNPG backup.
- Port `19091` busy → fail loudly (no automatic port picking).
- Init container non-zero → `compose up --wait` fails; do not proceed to k3d backup steps.

## Testing

- `just --justfile examples/disaster-recovery/justfile test-isolation` updated for compose/Garage rename.
- Live proof remains `ci-e2e` / manual two-cluster path once Compose is up (existing CNPG marker/backup/restore checks).

## Acceptance

1. `docker compose -f examples/disaster-recovery/compose.yml up -d --wait` brings up healthy Garage and successful post-init without Just `object-store-up`.
2. Source cluster can Complete a CNPG Backup to `host.k3d.internal:19091` bucket `cnpg`; recovery cluster restores from the same prefix.
3. No MinIO/Seaweed names remain in DR justfile, scripts, CI env, or README object-store section.
4. In-cluster Garage GitOps/TF behavior unchanged.
