# DR Teardown Terraform Destroy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use
> superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** Always run Terraform destroy for DR workspaces `source` and
`recovery` while k3d/Tailscale operator are up, then hard-delete clusters, so
Ingress MagicDNS names are freed.

**Architecture:** Add `scripts/destroy.sh` (soft-skip if API dead) plus just
recipes `destroy-source`, `destroy-recovery`, `destroy-all`. CI `if: always()`
calls destroy before `k3d cluster delete`. No Tailscale API/CLI cleanup in
v1; operator device orphan is accepted.

**Tech Stack:** Terraform 1.15.0, k3d, just, bash, GitHub Actions, SOPS

**Spec:**
[DR teardown terraform destroy design](../specs/2026-11-13-dr-teardown-terraform-destroy-design.md)

## Global Constraints

- Destroy while kube API is up; never rely on ephemeral Tailscale nodes.
- No Tailscale API / CLI remote device delete in this change.
- Operator hostname orphan (`tailscale-operator-*`) is accepted for v1.
- `ci-e2e` must not call destroy; teardown stays in workflow + explicit
  recipes.
- Soft-skip destroy when kubeconfig missing or `kubectl get nodes` fails;
  CI wraps destroy with `|| true` before `k3d cluster delete`.
- Same secrets as provision (`gen-env.sh` / `secrets.enc.yaml` +
  `SOPS_AGE_KEY`).
- No `PG_CONN_STR` / Neon in DR justfile or workflow.
- Markdown lines ≤ 100 characters (`.editorconfig`).
- Prefer `devbox run --` for pinned tools when running commands.

## File map

| Path | Responsibility |
| --- | --- |
| `examples/disaster-recovery/scripts/destroy.sh` | Destroy one workspace; soft-skip if API dead |
| `examples/disaster-recovery/justfile` | Recipes `destroy-source` / `destroy-recovery` / `destroy-all`; update header |
| `examples/disaster-recovery/tests/isolation.sh` | Require destroy recipes + CI order; drop destroy ban |
| `.github/workflows/dr-test.yaml` | `always()`: destroy then k3d delete |
| `examples/disaster-recovery/README.md` | Cleanup section: destroy before delete |

## Review Focus

- Destroy must not call `k3d cluster delete` (workflow owns hard delete).
- Isolation must not forbid legitimate `destroy-*` recipes.
- Missing Garage `.env` / SOPS on teardown must not block hard delete in CI.
- Recovery then source order in `destroy-all`.

---

### Task 1: Failing isolation asserts for destroy teardown

**Files:**
- Modify: `examples/disaster-recovery/tests/isolation.sh`
- Test: same file (run before implementation exists)

**Interfaces:**
- Consumes: justfile recipe names `destroy-source`, `destroy-recovery`,
  `destroy-all`; workflow strings `destroy-recovery` / `destroy-source` /
  `destroy-all` and `k3d cluster delete`
- Produces: failing asserts that Task 2–3 must satisfy

- [ ] **Step 1: Replace the destroy ban with require/order asserts**

In `examples/disaster-recovery/tests/isolation.sh`, **delete** these blocks:

```bash
if grep -Eq '^destroy:|^k3d-down:' "$jf"; then
  fail "destructive destroy/k3d-down recipe present (not allowed as harness default)"
fi
```

and the `k3d cluster delete|just k3d-down|just destroy` ban on the justfile
(keep a narrower check that destroy recipes must not themselves run
`k3d cluster delete`).

Insert after the provision recipe checks (near the `just --list` section):

```bash
# Teardown: TF destroy while API up; k3d delete stays in CI workflow.
list="$(just --justfile "$jf" --list)"
echo "$list" | grep -q 'destroy-source' || fail "missing recipe destroy-source"
echo "$list" | grep -q 'destroy-recovery' || fail "missing recipe destroy-recovery"
echo "$list" | grep -q 'destroy-all' || fail "missing recipe destroy-all"

destroy_src="$(grep -A30 '^destroy-source:' "$jf")"
echo "$destroy_src" | grep -q 'destroy.sh' \
  || fail "destroy-source must call destroy.sh"
echo "$destroy_src" | grep -Eq 'k3d cluster delete|k3d-down' \
  && fail "destroy-source must not delete k3d clusters"

destroy_rec="$(grep -A30 '^destroy-recovery:' "$jf")"
echo "$destroy_rec" | grep -q 'destroy.sh' \
  || fail "destroy-recovery must call destroy.sh"
echo "$destroy_rec" | grep -Eq 'k3d cluster delete|k3d-down' \
  && fail "destroy-recovery must not delete k3d clusters"

destroy_all="$(grep -A40 '^destroy-all:' "$jf")"
echo "$destroy_all" | grep -q 'destroy-recovery' \
  || fail "destroy-all must call destroy-recovery"
echo "$destroy_all" | grep -q 'destroy-source' \
  || fail "destroy-all must call destroy-source"

ci_e2e="$(grep -A40 '^ci-e2e:' "$jf")"
echo "$ci_e2e" | grep -Eq 'destroy-source|destroy-recovery|destroy-all' \
  && fail "ci-e2e must not call destroy (teardown is workflow always())"
```

If `list=` is already assigned earlier in the file, reuse that variable and
only add the three `grep -q 'destroy-*'` lines there instead of duplicating
`list=`.

Add workflow asserts near the existing `if: always()` check:

```bash
# Destroy before hard delete (Tailscale Ingress cleanup).
if grep -Fq 'destroy-all' "$wf"; then
  pass "dr-test teardown uses destroy-all"
else
  grep -Fq 'destroy-recovery' "$wf" \
    || fail "dr-test must call destroy-recovery"
  grep -Fq 'destroy-source' "$wf" \
    || fail "dr-test must call destroy-source"
fi
destroy_line="$(grep -nE 'destroy-all|destroy-recovery|destroy-source' "$wf" \
  | head -1 | cut -d: -f1)"
k3d_line="$(grep -n 'k3d cluster delete' "$wf" | head -1 | cut -d: -f1)"
[[ -n "$destroy_line" && -n "$k3d_line" ]] \
  || fail "dr-test must mention destroy and k3d cluster delete"
(( destroy_line < k3d_line )) \
  || fail "dr-test must terraform-destroy before k3d cluster delete"
```

Keep `grep -Fq 'if: always()' "$wf"`.

- [ ] **Step 2: Run isolation and confirm new asserts fail**

Run:

```bash
devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation
```

Expected: FAIL with `missing recipe destroy-source` (or similar). Do not
implement recipes yet.

- [ ] **Step 3: Commit the failing test updates**

```bash
git add examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
test(dr): require terraform destroy before k3d delete

EOF
)"
```

---

### Task 2: `destroy.sh` + just recipes

**Files:**
- Create: `examples/disaster-recovery/scripts/destroy.sh`
- Modify: `examples/disaster-recovery/justfile` (header + recipes)
- Test: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: `common.sh` (`dr_root`, `load_garage_env`, `s3_endpoint`);
  env `KUBECONFIG`, `DR_TF_ENV` / `ENV`, Garage keys from `.env`
- Produces: `destroy.sh source|recovery` exit 0 on soft-skip or successful
  destroy; non-zero on hard destroy failure; just recipes wrap it

- [ ] **Step 1: Create `examples/disaster-recovery/scripts/destroy.sh`**

```bash
#!/usr/bin/env bash
# Terraform destroy for one DR workspace while the API is up.
# Soft-skips (exit 0) if kubeconfig missing or nodes unreachable.
# Usage: destroy.sh source|recovery
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

workspace="${1:?usage: destroy.sh source|recovery}"
case "$workspace" in
  source|recovery) ;;
  *) echo "workspace must be source or recovery" >&2; exit 1 ;;
esac

kc="${KUBECONFIG:-}"
if [[ -z "$kc" || ! -f "$kc" ]]; then
  echo "destroy.sh: soft-skip $workspace (KUBECONFIG missing: ${kc:-unset})" >&2
  exit 0
fi
if ! kubectl get nodes >/dev/null 2>&1; then
  echo "destroy.sh: soft-skip $workspace (kubectl get nodes failed)" >&2
  exit 0
fi

if [[ ! -f "$garage_env" ]]; then
  echo "destroy.sh: soft-skip $workspace (missing $garage_env)" >&2
  exit 0
fi
load_garage_env

root="$dr_root"
dest="s3://${S3_BUCKET:-cnpg}/cluster/postgresql"
endpoint="$(s3_endpoint)"
dr_env="${DR_TF_ENV:-${ENV:-k3ddr}}"

tf_vars=(
  -var="env=${dr_env}"
  -var="postgresql_backup_s3_endpoint=${endpoint}"
  -var="postgresql_backup_s3_bucket=${S3_BUCKET:-cnpg}"
  -var="postgresql_backup_s3_access_key=${GARAGE_DEFAULT_ACCESS_KEY}"
  -var="postgresql_backup_s3_secret_key=${GARAGE_DEFAULT_SECRET_KEY}"
  -var="postgresql_backup_s3_destination_path=${dest}"
)

terraform -chdir="$root" init -input=false
terraform -chdir="$root" workspace select "$workspace" \
  || {
    echo "destroy.sh: soft-skip $workspace (terraform workspace missing)" >&2
    exit 0
  }

echo "destroy.sh: terraform apply -destroy workspace=$workspace env=$dr_env"
terraform -chdir="$root" apply -destroy -auto-approve "${tf_vars[@]}"
sanitized_log "destroy-${workspace} ok"
```

Make executable: `chmod +x examples/disaster-recovery/scripts/destroy.sh`.

- [ ] **Step 2: Update justfile header and add recipes**

Replace the justfile header comment that says cleanup needs explicit later
permission with text that destroy recipes exist and CI calls them before
`k3d cluster delete`.

Add recipes (after `provision-recovery`, before `ci-e2e`):

```just
# TF destroy source workspace while API up (does not k3d delete).
[group('dr')]
destroy-source:
    #!/usr/bin/env bash
    set -euo pipefail
    export KUBECONFIG={{quote(source_kubeconfig)}}
    export KUBE_CONFIG_PATH={{quote(source_kubeconfig)}}
    {{bash}} {{quote(scripts + "/destroy.sh")}} source

# TF destroy recovery workspace while API up (does not k3d delete).
[group('dr')]
destroy-recovery:
    #!/usr/bin/env bash
    set -euo pipefail
    export KUBECONFIG={{quote(recovery_kubeconfig)}}
    export KUBE_CONFIG_PATH={{quote(recovery_kubeconfig)}}
    {{bash}} {{quote(scripts + "/destroy.sh")}} recovery

# Destroy recovery then source. Soft halves: continue on failure.
[group('dr')]
destroy-all:
    #!/usr/bin/env bash
    set -euo pipefail
    just --justfile {{justfile()}} destroy-recovery || true
    just --justfile {{justfile()}} destroy-source || true
```

Also update the `inventory` recipe final line that says cleanup is not run /
approval required — point to `destroy-*` then manual/CI `k3d cluster delete`.

Do **not** add `k3d cluster delete` to these recipes.

- [ ] **Step 3: Re-run isolation (expect workflow asserts still failing)**

Run:

```bash
devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation
```

Expected: recipe asserts PASS; workflow order asserts still FAIL until
Task 3.

- [ ] **Step 4: Commit**

```bash
git add examples/disaster-recovery/scripts/destroy.sh \
  examples/disaster-recovery/justfile
git commit -m "$(cat <<'EOF'
feat(dr): add terraform destroy recipes for DR workspaces

EOF
)"
```

---

### Task 3: CI workflow + README

**Files:**
- Modify: `.github/workflows/dr-test.yaml`
- Modify: `examples/disaster-recovery/README.md`
- Test: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: `just destroy-all` (or destroy-recovery + destroy-source);
  existing `DR_*` env and `SOPS_AGE_KEY`
- Produces: `always()` teardown that destroys before `k3d cluster delete`

- [ ] **Step 1: Update the Tear down step**

Replace the Tear down step body in `.github/workflows/dr-test.yaml` with:

```yaml
      - name: Tear down this run's clusters
        if: always()
        run: |
          set -euo pipefail
          # TF destroy while API/operator up → Ingress proxies leave the
          # tailnet. Operator device may remain (spec follow-up).
          just --justfile examples/disaster-recovery/justfile destroy-all || true
          k3d cluster delete "$DR_SOURCE_CLUSTER" || true
          k3d cluster delete "$DR_RECOVERY_CLUSTER" || true
          docker compose -f examples/disaster-recovery/compose.yml down -v || true
          rm -f "$DR_SOURCE_KUBECONFIG" "$DR_RECOVERY_KUBECONFIG"
          echo "destroyed TF + deleted clusters=$DR_SOURCE_CLUSTER $DR_RECOVERY_CLUSTER garage compose down"
```

`destroy-all` already soft-continues per half; outer `|| true` covers just
missing / unexpected failures. Keep Garage compose after k3d delete.

- [ ] **Step 2: Rewrite README Cleanup section**

Replace the "## Cleanup" section in
`examples/disaster-recovery/README.md` with:

```markdown
## Cleanup

Before hard-deleting k3d clusters, destroy Terraform state while the API
(and Tailscale operator) are up so Ingress proxies free MagicDNS names:

```bash
just --justfile examples/disaster-recovery/justfile destroy-all
# then, if needed:
k3d cluster delete k3d-dr-source k3d-dr-recovery
```

CI `dr-test` always runs `destroy-all` then `k3d cluster delete`. The
Tailscale operator device hostname may remain; Ingress names should not.
Ephemeral nodes / API device delete are out of scope for this harness.
```

Keep lines ≤ 100 characters where possible; fenced bash blocks are fine.

- [ ] **Step 3: Run isolation — expect PASS**

Run:

```bash
devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation
```

Expected: `PASS: justfile and full GitOps DR isolation` (and other PASS
lines). Fix any assert mismatches without weakening the destroy-before-delete
order check.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/dr-test.yaml \
  examples/disaster-recovery/README.md
git commit -m "$(cat <<'EOF'
ci(dr): terraform destroy before k3d cluster delete

EOF
)"
```

---

### Task 4: Live sanity (optional when Docker/k3d available)

**Files:** none required

**Interfaces:**
- Consumes: working local or CI clusters from a prior `ci-e2e` / provision
- Produces: evidence that destroy soft-skips cleanly with no cluster

- [ ] **Step 1: Soft-skip without cluster**

Unset or point at a missing kubeconfig:

```bash
export KUBECONFIG=/tmp/dr-missing-kubeconfig
bash examples/disaster-recovery/scripts/destroy.sh source
echo exit=$?
```

Expected: stderr soft-skip message; `exit=0`.

- [ ] **Step 2: If a live DR source cluster exists, destroy once**

Only when Docker/k3d and a provisioned source cluster are available:

```bash
eval "$(just --justfile examples/disaster-recovery/justfile print-source-env)"
# ensure KUBECONFIG points at a live source cluster
just --justfile examples/disaster-recovery/justfile destroy-source
```

Expected: terraform destroy completes (or soft-skip if already empty). Do
**not** claim Tailscale Machines cleanup without a human/admin check.

If Docker/k3d unavailable: stop and note that in the PR; isolation PASS is
still required.

- [ ] **Step 3: Commit only if Step 2 forced doc/script fixes**

Otherwise no commit.

---

## Spec coverage (self-review)

| Spec requirement | Task |
| --- | --- |
| `destroy-source` / `destroy-recovery` / `destroy-all` | 2 |
| Soft-skip when API/kubeconfig gone | 2 (`destroy.sh`) |
| CI `always()` destroy before `k3d delete` | 3 |
| Isolation require recipes + order | 1 |
| `ci-e2e` must not destroy | 1 |
| README cleanup note + operator orphan | 3 |
| No ephemeral / API / CLI delete | Non-goals; no tasks add them |
| Same secrets as provision | 2 (`load_garage_env` + SOPS via TF) |

## Placeholder / consistency check

- Script name `destroy.sh`; recipes call it with `source` | `recovery`.
- CI uses `destroy-all` (covers both workspaces; recovery then source).
- Isolation accepts workflow `destroy-all` **or** both half recipes;
  order check uses first destroy mention vs first `k3d cluster delete`.
