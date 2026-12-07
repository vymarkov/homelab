# DR host Garage via Docker Compose Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the DR harness host SeaweedFS/MinIO-named S3 stand-in with Docker Compose Garage (`examples/disaster-recovery/compose.yml` + post-init), started via two-step `up -d --wait garage` then `run --rm garage-init` (no Just `object-store-up`).

**Architecture:** Single-node Garage on the worker host (chart-aligned `--single-node --default-bucket`), S3 published on `19091→3900`, one-shot `garage-init` after health. CNPG source/recovery clusters keep using `http://host.k3d.internal:19091`. Credentials live in gitignored `examples/disaster-recovery/.env`.

**Tech Stack:** Docker Compose, `dxflrs/garage:v2.5.0` (`sha256:677e5b758e4425a325b811c425c026bf35a4bf42f7ddbaa773de3f4fd779a5a5`), `amazon/aws-cli:2.22.35`, Just, bash, k3d CNPG harness on branch `refactor/examples-dr`.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-11-11-dr-garage-compose-design.md`
- Base branch for harness files: **`refactor/examples-dr`** (current workspace may lack `k3d-local/`; start from that branch or cherry-pick onto it)
- Scope: `examples/disaster-recovery/` + `.github/workflows/dr-test.yaml` only — no in-cluster Garage / `terraform/object-storage.tf` / `examples/complete` changes
- No `COMPOSE_PROJECT_NAME` overrides; default project name only
- No Just `object-store-up`; start with `up -d --wait garage` then `run --rm garage-init`
- Region `garage`, bucket `cnpg`, host port default `19091`
- Never commit `.env` or print secret values
- Do not add new `examples/*/variables.tf` blocks
- Source-storage loss remains out of scope

## File map

| Path | Responsibility |
| --- | --- |
| `examples/disaster-recovery/compose.yml` | Garage + post-init services |
| `examples/disaster-recovery/garage.toml` | Server config (chart-shaped) |
| `examples/disaster-recovery/.env.example` | Documented required vars |
| `examples/disaster-recovery/gen-env.sh` | Create `.env` once (human + CI); not a Just recipe |
| `examples/disaster-recovery/k3d-local/scripts/common.sh` | Load `.env`, `s3_endpoint`, drop MinIO/Seaweed |
| `…/enable-source-backups.sh`, `restore.sh`, `backup-now.sh` | Use `GARAGE_DEFAULT_*` / `AWS_*` |
| `examples/disaster-recovery/justfile` | Drop `object-store-up`; inventory via compose; `ci-e2e` starts compose |
| Delete `…/scripts/object-store-up.sh` | Removed |
| `examples/disaster-recovery/tests/isolation.sh` | Assert compose + rename |
| `examples/disaster-recovery/k3d-local/.gitignore` | Drop seaweed/minio entries |
| `examples/disaster-recovery/README.md` | Compose instructions |
| `.github/workflows/dr-test.yaml` | gen-env + compose up/down; drop MINIO env |

---

### Task 1: Isolation tests for Compose + rename (TDD)

**Files:**
- Modify: `examples/disaster-recovery/tests/isolation.sh`
- Test: same file (run via just)

**Interfaces:**
- Consumes: nothing new yet (tests fail until later tasks)
- Produces: assertions later tasks must satisfy

- [ ] **Step 1: Ensure you are on the harness branch**

```bash
git fetch origin refactor/examples-dr
git checkout refactor/examples-dr
# or: git checkout -b feat/dr-garage-compose origin/refactor/examples-dr
test -f examples/disaster-recovery/justfile
test -d examples/disaster-recovery/k3d-local/scripts
```

Expected: files exist.

- [ ] **Step 2: Write failing assertions at the end of `tests/isolation.sh` (before final summary)**

Add:

```bash
dr_root="$root/examples/disaster-recovery"
[[ -f "$dr_root/compose.yml" ]] || fail "missing examples/disaster-recovery/compose.yml"
grep -Eq 'image:.*dxflrs/garage' "$dr_root/compose.yml" || fail "compose.yml must use dxflrs/garage"
grep -Eq 'garage-init|ensure-bucket|init:' "$dr_root/compose.yml" || fail "compose.yml must define a post-init service"
grep -Fq '19091:3900' "$dr_root/compose.yml" || fail "compose.yml must publish host 19091 -> 3900"
[[ -f "$dr_root/garage.toml" ]] || fail "missing examples/disaster-recovery/garage.toml"
[[ -f "$dr_root/.env.example" ]] || fail "missing examples/disaster-recovery/.env.example"
[[ -f "$dr_root/gen-env.sh" ]] || fail "missing examples/disaster-recovery/gen-env.sh"
if grep -R -E 'object-store-up|MINIO_|seaweed|SeaweedFS|chrislusf/seaweedfs|\.minio\.env|DR_S3_JSON' \
  "$dr_root/justfile" "$dr_root/k3d-local/scripts" "$dr_root/README.md" 2>/dev/null \
  | grep -v '^Binary'; then
  fail "DR harness must not retain MinIO/Seaweed/object-store-up names"
fi
grep -Fq 'docker compose' "$dr_root/justfile" || fail "ci-e2e/inventory must invoke docker compose"
pass "dr host garage compose wiring"
```

- [ ] **Step 3: Run isolation tests; confirm new asserts fail**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation`

Expected: FAIL on missing `compose.yml` (or related).

- [ ] **Step 4: Commit**

```bash
git add examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
test(dr): require host Garage compose wiring

Fail until Seaweed/MinIO object-store-up is replaced by compose.yml.
EOF
)"
```

---

### Task 2: Compose stack + env template + gen-env

**Files:**
- Create: `examples/disaster-recovery/compose.yml`
- Create: `examples/disaster-recovery/garage.toml`
- Create: `examples/disaster-recovery/.env.example`
- Create: `examples/disaster-recovery/gen-env.sh`
- Modify: `examples/disaster-recovery/k3d-local/.gitignore`

**Interfaces:**
- Consumes: none
- Produces:
  - Compose project default name from directory / `name: disaster-recovery`
  - `.env` keys: `GARAGE_RPC_SECRET`, `GARAGE_DEFAULT_ACCESS_KEY`, `GARAGE_DEFAULT_SECRET_KEY`, `GARAGE_DEFAULT_BUCKET`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`, `S3_BUCKET`, `S3_REGION`
  - `gen-env.sh` writes `examples/disaster-recovery/.env` if missing (mode `0600`)

- [ ] **Step 1: Add `garage.toml`**

```toml
replication_factor = 1
metadata_dir = "/var/lib/garage/meta"
data_dir = "/var/lib/garage/data"
db_engine = "sqlite"
metadata_auto_snapshot_interval = "6h"
rpc_bind_addr = "[::]:3901"

[s3_api]
api_bind_addr = "[::]:3900"
s3_region = "garage"

[admin]
api_bind_addr = "[::]:3903"
```

- [ ] **Step 2: Add `compose.yml`**

```yaml
name: disaster-recovery

services:
  garage:
    image: dxflrs/garage:v2.5.0@sha256:677e5b758e4425a325b811c425c026bf35a4bf42f7ddbaa773de3f4fd779a5a5
    command: ["/garage", "server", "--single-node", "--default-bucket"]
    env_file: .env
    environment:
      GARAGE_RPC_SECRET: ${GARAGE_RPC_SECRET}
      GARAGE_DEFAULT_ACCESS_KEY: ${GARAGE_DEFAULT_ACCESS_KEY}
      GARAGE_DEFAULT_SECRET_KEY: ${GARAGE_DEFAULT_SECRET_KEY}
      GARAGE_DEFAULT_BUCKET: ${GARAGE_DEFAULT_BUCKET:-cnpg}
    ports:
      - "19091:3900"
    volumes:
      - ./garage.toml:/etc/garage.toml:ro
      - garage-meta:/var/lib/garage/meta
      - garage-data:/var/lib/garage/data
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:3903/health"]
      interval: 2s
      timeout: 3s
      retries: 30
      start_period: 5s

  garage-init:
    image: amazon/aws-cli:2.22.35@sha256:6977c83ae3dc99f28fcf8276b9ea5eec33833cd5be40574b34112e98113ec7a2
    depends_on:
      garage:
        condition: service_healthy
    env_file: .env
    environment:
      AWS_ACCESS_KEY_ID: ${AWS_ACCESS_KEY_ID}
      AWS_SECRET_ACCESS_KEY: ${AWS_SECRET_ACCESS_KEY}
      AWS_DEFAULT_REGION: ${AWS_DEFAULT_REGION:-garage}
      AWS_ENDPOINT_URL: http://garage:3900
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -eu
        bucket="$${S3_BUCKET:-cnpg}"
        i=0
        while [ "$$i" -lt 30 ]; do
          if aws s3api head-bucket --bucket "$$bucket" >/dev/null 2>&1; then
            echo "bucket $$bucket ready"
            exit 0
          fi
          aws s3api create-bucket --bucket "$$bucket" --region "$${AWS_DEFAULT_REGION}" >/dev/null 2>&1 || true
          i=$$((i + 1))
          sleep 2
        done
        echo "bucket $$bucket not ready" >&2
        exit 1
    restart: "no"

volumes:
  garage-meta:
  garage-data:
```

Note: if the Garage image lacks `wget`, switch healthcheck to `CMD-SHELL` with `/garage` status or `curl` after verifying the image; do not invent a probe that fails forever.

- [ ] **Step 3: Add `.env.example`**

```bash
# Copy to .env and fill, or run ./gen-env.sh
GARAGE_RPC_SECRET=
GARAGE_DEFAULT_ACCESS_KEY=
GARAGE_DEFAULT_SECRET_KEY=
GARAGE_DEFAULT_BUCKET=cnpg
AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
AWS_DEFAULT_REGION=garage
S3_BUCKET=cnpg
S3_REGION=garage
```

- [ ] **Step 4: Add executable `gen-env.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
env_file="${DR_GARAGE_ENV:-$root/.env}"
if [[ -f "$env_file" ]]; then
  echo "exists=$env_file"
  exit 0
fi
rpc="$(python3 -c 'import os,binascii; print(binascii.hexlify(os.urandom(32)).decode())')"
ak="GK$(python3 -c 'import os,binascii; print(binascii.hexlify(os.urandom(12)).decode())')"
sk="$(python3 -c 'import os,binascii; print(binascii.hexlify(os.urandom(32)).decode())')"
umask 077
cat >"$env_file" <<EOF
GARAGE_RPC_SECRET=$rpc
GARAGE_DEFAULT_ACCESS_KEY=$ak
GARAGE_DEFAULT_SECRET_KEY=$sk
GARAGE_DEFAULT_BUCKET=cnpg
AWS_ACCESS_KEY_ID=$ak
AWS_SECRET_ACCESS_KEY=$sk
AWS_DEFAULT_REGION=garage
S3_BUCKET=cnpg
S3_REGION=garage
EOF
echo "wrote=$env_file"
```

- [ ] **Step 5: Update `k3d-local/.gitignore`**

Remove `.minio.env` and `.seaweed-s3.json` lines (root `.gitignore` already covers `.env`).

- [ ] **Step 6: Smoke compose (no k3d)**

```bash
cd examples/disaster-recovery
chmod +x gen-env.sh
./gen-env.sh
docker compose -f compose.yml up -d --wait
docker compose -f compose.yml ps
docker compose -f compose.yml run --rm --no-deps garage-init || true
# Prefer: up --wait already waited for init if depends_on+health worked
docker compose -f compose.yml down
```

Expected: Garage healthy; init exits 0; bucket `cnpg` ensured. If healthcheck binary missing, fix probe before continuing.

- [ ] **Step 7: Re-run isolation; expect rename asserts still fail (scripts/justfile not updated)**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation`

Expected: FAIL on MinIO/Seaweed leftovers or missing `docker compose` in justfile — not on missing `compose.yml`.

- [ ] **Step 8: Commit**

```bash
git add examples/disaster-recovery/compose.yml \
  examples/disaster-recovery/garage.toml \
  examples/disaster-recovery/.env.example \
  examples/disaster-recovery/gen-env.sh \
  examples/disaster-recovery/k3d-local/.gitignore
git commit -m "$(cat <<'EOF'
feat(dr): add host Garage docker compose stack

Replace SeaweedFS planning with chart-aligned Garage + post-init.
EOF
)"
```

---

### Task 3: Point harness scripts at Garage `.env`

**Files:**
- Modify: `examples/disaster-recovery/k3d-local/scripts/common.sh`
- Modify: `examples/disaster-recovery/k3d-local/scripts/enable-source-backups.sh`
- Modify: `examples/disaster-recovery/k3d-local/scripts/restore.sh`
- Modify: `examples/disaster-recovery/k3d-local/scripts/backup-now.sh`
- Delete: `examples/disaster-recovery/k3d-local/scripts/object-store-up.sh`

**Interfaces:**
- Consumes: `examples/disaster-recovery/.env` (`DR_GARAGE_ENV` override)
- Produces:
  - `load_garage_env()` — sources env file
  - `s3_endpoint()` → `http://host.k3d.internal:${GARAGE_S3_PORT:-19091}`
  - Secret YAML fields use `${GARAGE_DEFAULT_ACCESS_KEY}` / `${GARAGE_DEFAULT_SECRET_KEY}` (fallback to `AWS_*`)

- [ ] **Step 1: Replace MinIO/Seaweed bits in `common.sh`**

Target shape:

```bash
dr_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
k3d_local="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
run_id_file="${DR_RUN_ID_FILE:-$k3d_local/.run-id}"
garage_env="${DR_GARAGE_ENV:-$dr_root/.env}"
garage_s3_port="${GARAGE_S3_PORT:-19091}"
bucket="${S3_BUCKET:-cnpg}"
s3_region="${S3_REGION:-garage}"
evidence_dir="${DR_EVIDENCE_DIR:-$k3d_local/evidence}"

s3_endpoint() {
  printf 'http://host.k3d.internal:%s' "$garage_s3_port"
}

load_garage_env() {
  [[ -f "$garage_env" ]] || { echo "missing $garage_env (run examples/disaster-recovery/gen-env.sh)" >&2; exit 1; }
  set -a
  # shellcheck disable=SC1090
  source "$garage_env"
  set +a
  : "${GARAGE_DEFAULT_ACCESS_KEY:=${AWS_ACCESS_KEY_ID:-}}"
  : "${GARAGE_DEFAULT_SECRET_KEY:=${AWS_SECRET_ACCESS_KEY:-}}"
  : "${AWS_ACCESS_KEY_ID:=${GARAGE_DEFAULT_ACCESS_KEY:-}}"
  : "${AWS_SECRET_ACCESS_KEY:=${GARAGE_DEFAULT_SECRET_KEY:-}}"
  [[ -n "${GARAGE_DEFAULT_ACCESS_KEY:-}" && -n "${GARAGE_DEFAULT_SECRET_KEY:-}" ]] \
    || { echo "Garage access keys missing in $garage_env" >&2; exit 1; }
}
```

Keep `ensure_run_id`, `storage_prefix`, `require_kubeconfig`, `sanitized_log` unchanged aside from any MinIO references.

- [ ] **Step 2: Update callers**

In `enable-source-backups.sh`, `restore.sh`, `backup-now.sh`:

- Replace `load_minio_env` → `load_garage_env`
- Replace `${MINIO_ROOT_USER}` → `${GARAGE_DEFAULT_ACCESS_KEY}`
- Replace `${MINIO_ROOT_PASSWORD}` → `${GARAGE_DEFAULT_SECRET_KEY}`
- Replace `${minio_port}` → `${garage_s3_port}`

- [ ] **Step 3: Delete `object-store-up.sh`**

```bash
git rm examples/disaster-recovery/k3d-local/scripts/object-store-up.sh
```

- [ ] **Step 4: Commit**

```bash
git add examples/disaster-recovery/k3d-local/scripts
git commit -m "$(cat <<'EOF'
refactor(dr): load Garage .env in CNPG harness scripts

Drop Seaweed object-store-up script and MinIO credential names.
EOF
)"
```

---

### Task 4: Justfile + README + CI

**Files:**
- Modify: `examples/disaster-recovery/justfile`
- Modify: `examples/disaster-recovery/README.md`
- Modify: `.github/workflows/dr-test.yaml`

**Interfaces:**
- Consumes: `compose.yml`, `gen-env.sh`, updated scripts
- Produces: `ci-e2e` starts Compose without Just object-store recipe; CI tears down with `docker compose down`

- [ ] **Step 1: Edit `justfile`**

- Remove `minio_name` / `minio_port` / `export MINIO_*`
- Remove the entire `object-store-up` recipe
- Change `ci-e2e` to:

```just
ci-e2e:
    #!/usr/bin/env bash
    set -euo pipefail
    root={{quote(justfile_directory())}}
    "$root/gen-env.sh"
    docker compose -f "$root/compose.yml" up -d --wait
    just --justfile {{justfile()}} k3d-up-source
    just --justfile {{justfile()}} enable-source-backups
    just --justfile {{justfile()}} marker-insert
    just --justfile {{justfile()}} backup-now
    just --justfile {{justfile()}} k3d-up-recovery
    just --justfile {{justfile()}} restore
    just --justfile {{justfile()}} restore-check
```

- Change `inventory` MinIO section to:

```bash
echo "=== garage compose ==="
docker compose -f {{quote(justfile_directory() + "/compose.yml")}} ps || true
```

- [ ] **Step 2: Update README object-store sections**

Replace SeaweedFS/MinIO/`object-store-up` with:

```bash
./examples/disaster-recovery/gen-env.sh
docker compose -f examples/disaster-recovery/compose.yml up -d --wait
```

State: host Garage via Compose, port `19091`, bucket `cnpg`, region `garage`, source-storage loss not tested. CI uses the same compose file.

- [ ] **Step 3: Update `.github/workflows/dr-test.yaml` env + teardown**

Remove: `MINIO_NAME`, `MINIO_PORT`, `DR_MINIO_ENV`, `DR_S3_JSON`.

Add (optional explicit path):

```yaml
DR_GARAGE_ENV: ${{ github.workspace }}/examples/disaster-recovery/.env
GARAGE_S3_PORT: "19091"
```

Keep unique k3d names/ports. Tear-down:

```bash
k3d cluster delete "$DR_SOURCE_CLUSTER" || true
k3d cluster delete "$DR_RECOVERY_CLUSTER" || true
docker compose -f examples/disaster-recovery/compose.yml down -v || true
rm -f "$DR_SOURCE_KUBECONFIG" "$DR_RECOVERY_KUBECONFIG"
```

`ci-e2e` already runs gen-env + compose up; workflow does not need a separate Just object-store step.

- [ ] **Step 4: Run isolation tests — expect PASS**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation`

Expected: PASS including `dr host garage compose wiring`.

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/justfile \
  examples/disaster-recovery/README.md \
  .github/workflows/dr-test.yaml
git commit -m "$(cat <<'EOF'
chore(dr): start Garage via compose in ci-e2e and CI

Remove object-store-up; document gen-env + compose up --wait.
EOF
)"
```

---

### Task 5: Live compose + harness smoke (required before done)

**Files:**
- None required unless fixes surface

**Interfaces:**
- Consumes: Tasks 1–4 deliverables
- Produces: evidence that Compose Garage serves CNPG backup path (or documented blocker if Docker/k3d unavailable)

- [ ] **Step 1: Bring up Garage**

```bash
./examples/disaster-recovery/gen-env.sh
docker compose -f examples/disaster-recovery/compose.yml up -d --wait
docker compose -f examples/disaster-recovery/compose.yml ps
```

Expected: `garage` healthy; `garage-init` exited 0.

- [ ] **Step 2: Host S3 list (no secret print)**

```bash
set -a && source examples/disaster-recovery/.env && set +a
docker run --rm --network host \
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
  -e AWS_DEFAULT_REGION=garage \
  amazon/aws-cli:2.22.35 \
  --endpoint-url http://127.0.0.1:19091 \
  s3 ls
```

Expected: includes `cnpg` (or empty list then `mb` only if init failed — treat as fail).

- [ ] **Step 3: If k3d available, run `ci-e2e` (or abbreviated source backup)**

```bash
devbox run -- just --justfile examples/disaster-recovery/justfile ci-e2e
```

Expected: backup Completed + restore-check passes. If Docker/k3d unavailable, **stop** and say so — do not claim success offline (AGENTS.md live verify rule). Owner may waive in writing.

- [ ] **Step 4: Commit any probe/fixes if needed; otherwise done**

```bash
# only if fixes were required
git status
git add -u examples/disaster-recovery .github/workflows/dr-test.yaml
git commit -m "$(cat <<'EOF'
fix(dr): make Garage compose health/init reliable on runner

EOF
)"
```

---

## Spec coverage checklist (self-review)

| Spec requirement | Task |
| --- | --- |
| `compose.yml` under `examples/disaster-recovery/` | 2 |
| Chart-like `--single-node --default-bucket` | 2 |
| Post-init one-shot service | 2 |
| No Just `object-store-up`; `docker compose up -d --wait` | 4 |
| Default compose project name only | 2 (`name: disaster-recovery`) |
| Full MinIO/Seaweed rename | 1, 3, 4 |
| `.env` + `.env.example` + gen outside Just | 2 |
| Port 19091, region garage, bucket cnpg | 2, 3 |
| Scripts/CI/README/isolation updated | 1, 3, 4 |
| Live proof / honest offline stop | 5 |
| No in-cluster Garage/TF changes | Global constraints |

## Placeholder / consistency notes

- Access key format `GK` + 12-byte hex matches `terraform/object-storage.tf`.
- RPC secret 32-byte hex matches chart/`random_id.garage_rpc`.
- Healthcheck may need adjustment if image has no `wget` — Task 2 Step 6 gates that.
- `ci-e2e` embeds gen-env + compose so workflow and local use one path.
