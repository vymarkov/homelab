#!/usr/bin/env bash
# Regression checks for local k3d DR harness (full GitOps + host Garage).
# No cluster mutations. No secret printing. The CI job runs on the Proxmox VM
# runner (homelab-infra ADR-013), with the toolchain and Tailscale preinstalled.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
dr="$root/examples/disaster-recovery"
jf="$dr/justfile"
wf="$root/.github/workflows/dr-test.yaml"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

[[ ! -d "$dr/k3d-local" ]] || fail "k3d-local/ must not exist"
[[ -f "$jf" ]] || fail "missing $jf"
[[ -f "$wf" ]] || fail "missing $wf"
grep -Fq 'runs-on: k3d-runner' "$wf" || fail "dr-test must target k3d-runner"
if grep -Fq 'runs-on: ubuntu-24.04' "$wf"; then
  fail "dr-test must not run on GitHub-hosted ubuntu-24.04"
fi
if grep -Fq 'Install DR toolchain' "$wf"; then
  fail "toolchain must be preinstalled on the runner"
fi
if grep -Fq 'tailscale/github-action' "$wf"; then
  fail "Tailscale must be host-level on the runner, not a workflow step"
fi
grep -Fq 'github.event.pull_request.head.repo.full_name == github.repository' "$wf" \
  || fail "dr-test must keep the same-repo fork guard"

if grep -Eq 'backend "pg"' "$dr/backend.tf"; then
  fail "examples/disaster-recovery must not declare a pg backend"
fi
grep -Eq 'backend "local"' "$dr/backend.tf" || fail "examples/disaster-recovery backend must be local"

if grep -Eq 'PG_CONN_STR' "$jf"; then
  fail "justfile must not invoke PG_CONN_STR"
fi
if grep -Fq 'ARGOCD_TARGET_REVISION' "$jf"; then
  fail "justfile must not carry runtime-repin plumbing (ARGOCD_TARGET_REVISION)"
fi

grep -Fq 'k3d-dr-source' "$jf" || fail "source cluster name k3d-dr-source not declared"
grep -Fq 'k3d-dr-recovery' "$jf" || fail "recovery cluster name k3d-dr-recovery not declared"
if grep -F 'homelab-sandbox' "$jf" | grep -vE 'must not|never' | grep -q .; then
  fail "justfile reuses homelab-sandbox"
fi

main_tf="$dr/main.tf"
[[ -f "$main_tf" ]] || fail "missing $main_tf"
# Dual module.k8s root with aliased providers (2026-11-14 design).
grep -Fq 'module "k8s_source"' "$main_tf" || fail "main.tf must declare module k8s_source"
grep -Fq 'module "k8s_recovery"' "$main_tf" || fail "main.tf must declare module k8s_recovery"
grep -Fq 'config_path' "$dr/providers.tf" || fail "providers.tf must set config_path"
grep -Eq 'alias[[:space:]]*=[[:space:]]*"source"' "$dr/providers.tf" || fail "providers.tf must alias source"
grep -Eq 'alias[[:space:]]*=[[:space:]]*"recovery"' "$dr/providers.tf" || fail "providers.tf must alias recovery"
grep -Fq 'kubeconfig-k3d-dr-source' "$dr/providers.tf" || fail "hardcoded source kubeconfig path missing"
grep -Fq 'kubeconfig-k3d-dr-recovery' "$dr/providers.tf" || fail "hardcoded recovery kubeconfig path missing"
if grep -q 'terraform.workspace' "$main_tf"; then fail "main.tf must not reference terraform.workspace"; fi
if grep -q 's3://cnpg' "$main_tf"; then fail "main.tf must not hardcode the bucket"; fi
if [[ -f "$dr/mailpit.tf" ]]; then fail "mailpit.tf must be deleted"; fi
if ! grep -q 'required_version' "$dr/main.tf" "$dr/providers.tf"; then
  fail "DR root must declare required_version (>= 1.5.0)"
fi
grep -Fq 'argocd_features_profile' "$main_tf" || fail "main.tf must set argocd_features_profile"
grep -Fq 'disaster-recovery-test' "$main_tf" \
  || fail "main.tf must use profile disaster-recovery-test"
if grep -Eq 'dr-source|dr-recovery' "$main_tf"; then
  fail "main.tf must not reference legacy dr-source/dr-recovery profiles"
fi
grep -Fq 'cloudnative_pg_enabled' "$main_tf" \
  || fail "main.tf must wire cloudnative_pg_enabled"
grep -Eq 'postgresql_restore_from_object_store[[:space:]]*=[[:space:]]*true' "$main_tf" \
  || fail "recovery module must set postgresql_restore_from_object_store = true"
grep -Fq 'postgresql_restore_cluster_name' "$main_tf" \
  || fail "main.tf must wire postgresql_restore_cluster_name"
if grep -Eq '^[[:space:]]*postgresql_restore_destination_path[[:space:]]*=' "$main_tf"; then
  fail "main.tf must not hardcode restore destination (rely on module fallback)"
fi
grep -Fq 'postgresql_backup_s3_destination_path' "$main_tf" \
  || fail "module.k8s must wire destination path"
grep -Fq 'postgresql_backup_s3_access_key' "$main_tf" \
  || fail "module.k8s must wire S3 access key"
if grep -q 'github_actions_runners_enabled' "$main_tf" "$dr/variables.tf"; then
  fail "DR must not wire github_actions_runners_enabled (ADR-027)"
fi
[[ -f "$dr/providers.tf" ]] || fail "missing providers.tf (SOPS)"
[[ -L "$dr/secrets.enc.yaml" || -f "$dr/secrets.enc.yaml" ]] \
  || fail "missing secrets.enc.yaml (symlink to complete preferred)"

readme="$dr/README.md"
grep -Fq 'no bare' "$readme" || fail "README must warn against bare apply/destroy"
grep -Fq 'single-operator' "$readme" || fail "README must note single-operator local state"
grep -Fq 'terraform.tfstate.d' "$readme" || fail "README must describe old workspace state cleanup"

ci_e2e="$(grep -A20 '^ci-e2e:' "$jf")"
echo "$ci_e2e" | grep -q 'provision-source' || fail "ci-e2e must call provision-source"
echo "$ci_e2e" | grep -q 'provision-recovery' || fail "ci-e2e must call provision-recovery"
echo "$ci_e2e" | grep -q 'marker-insert' || fail "ci-e2e must call marker-insert"
echo "$ci_e2e" | grep -q 'GARAGE_S3_PORT' || fail "ci-e2e must pin GARAGE_S3_PORT"

command -v just >/dev/null || fail "just not installed"
list="$(just --justfile "$jf" --list)"
echo "$list" | grep -q 'k3d-up-source' || fail "missing recipe k3d-up-source"
echo "$list" | grep -q 'provision-source' || fail "missing recipe provision-source"
echo "$list" | grep -q 'marker-insert' || fail "missing recipe marker-insert"
echo "$list" | grep -q 'ci-e2e' || fail "missing recipe ci-e2e"
if grep -Fq 'DR_NO_TAILSCALE' "$jf" "$wf"; then
  fail "DR_NO_TAILSCALE must be removed (DR is offline-only)"
fi
# Teardown: TF destroy while API up; k3d delete stays in CI workflow.
echo "$list" | grep -q 'destroy-source' || fail "missing recipe destroy-source"
echo "$list" | grep -q 'destroy-recovery' || fail "missing recipe destroy-recovery"
echo "$list" | grep -q 'destroy-all' || fail "missing recipe destroy-all"
echo "$list" | grep -q 'object-store-up' && fail "object-store-up recipe must be removed"

grep -q '^destroy ' "$jf" || fail "justfile missing destroy recipe"
grep -Fq 'plan -destroy' "$jf" || fail "destroy must run plan -destroy before apply -destroy"
grep -Fq 'workspace select default' "$jf" || fail "just test-isolation must select default workspace"
if grep -q 'workspace select source' "$jf"; then fail "justfile must not select the source workspace"; fi

destroy_src="$(grep -A5 '^destroy-source:' "$jf")"
echo "$destroy_src" | grep -q '(destroy "source"' \
  || fail "destroy-source must call the inlined destroy recipe"
echo "$destroy_src" | grep -Eq 'k3d cluster delete|k3d-down' \
  && fail "destroy-source must not delete k3d clusters"

destroy_rec="$(grep -A5 '^destroy-recovery:' "$jf")"
echo "$destroy_rec" | grep -q '(destroy "recovery"' \
  || fail "destroy-recovery must call the inlined destroy recipe"
echo "$destroy_rec" | grep -Eq 'k3d cluster delete|k3d-down' \
  && fail "destroy-recovery must not delete k3d clusters"

destroy_all="$(grep -A40 '^destroy-all:' "$jf")"
echo "$destroy_all" | grep -q 'destroy-recovery' \
  || fail "destroy-all must call destroy-recovery"
echo "$destroy_all" | grep -q 'destroy-source' \
  || fail "destroy-all must call destroy-source"

echo "$ci_e2e" | grep -Eq 'destroy-source|destroy-recovery|destroy-all' \
  && fail "ci-e2e must not call destroy (teardown is workflow always())"

grep -q '^k3d-create ' "$jf" || fail "justfile missing k3d-create recipe"
grep -q 'cluster create' "$jf" \
  || fail "justfile k3d-create must create the cluster"
grep -Fq 'name: postgresql' "$dr/manifests/backup.yaml" \
  || fail "backup manifest must target Cluster/postgresql"

# Thin recipes must apply the DR manifests and label the run (Tasks 3-7).
grep -Fq '"/marker-job.yaml"' "$jf" || fail "marker-insert must apply the manifest"
grep -Fq '"/backup.yaml"' "$jf" || fail "backup-now must apply the manifest"
grep -Fq '"/restore-check-job.yaml"' "$jf" || fail "restore-check must apply the manifest"
grep -Fq 'dr-run' "$jf" || fail "recipes must write ConfigMap/dr-run"
grep -Fq -- '--timeout=' "$jf" || fail "kubectl waits must set an explicit timeout"
# provision must stage the role module with Cluster/root off first (Task 6).
grep -Fq 'module.k8s_{{role}}.kubernetes_manifest.argocd_root' "$jf" \
  || fail "provision guard must be role-scoped"
grep -Fq 'argocd_root_app_enabled=false' "$jf" || fail "provision must stage root off first"
grep -Fq 'cloudnative_pg_enabled=false' "$jf" || fail "provision must stage the Cluster off first"
grep -Fq 'target="-target=module.k8s_' "$jf" || fail "provision must target the role module"
# provision must wait for the operator Application to be created before health
# (the ApplicationSet generates it asynchronously after root sync).
grep -Fq -- '--for=create' "$jf" \
  || fail "provision must wait for platform-cnpg-operator creation before health"
# S3 credentials ride TF_VAR_* only; never inlined as -var= on the command line.
grep -Eq 'TF_VAR_postgresql_backup_s3_(access|secret)_key' "$jf" \
  || fail "S3 keys must be exported as TF_VAR_postgresql_backup_s3_*"
if grep -Eq -- '-var=postgresql_backup_s3_(access|secret)_key' "$jf"; then
  fail "S3 keys must not be passed via -var= (use TF_VAR_*)"
fi

just --justfile "$jf" --dry-run k3d-up-recovery >/tmp/dr-dry-recovery.txt 2>&1 \
  || fail "dry-run k3d-up-recovery failed"
if grep -E 'cluster delete|k3d-down' /tmp/dr-dry-recovery.txt; then
  fail "dry-run recovery is destructive"
fi

# Single Argo DR test profile + CNPG value files
dr_features="$root/argocd/config/disaster-recovery-test.yaml"
dr_prof="$root/argocd/profiles/disaster-recovery-test/kustomization.yaml"
[[ -f "$dr_features" ]] || fail "missing disaster-recovery-test.yaml"
[[ -f "$dr_prof" ]] || fail "missing profiles/disaster-recovery-test"
for legacy in \
  features.dr-source.yaml features.dr-recovery.yaml \
  features.dr-recovery-offline.yaml \
  profiles/dr-source profiles/dr-recovery \
  profiles/dr-source-offline profiles/dr-recovery-offline; do
  [[ ! -e "$root/argocd/$legacy" ]] \
    || fail "legacy DR path must be removed: argocd/${legacy}"
done
# Overlay: Argo Cluster paths disabled (TF owns Cluster)
awk '/name: platform-cnpg-cluster-helm$/{getline; if ($0 !~ /enabled: "false"/) exit 1}' \
  "$dr_features" \
  || fail "platform-cnpg-cluster-helm must be enabled false (TF owns Cluster)"
awk '/name: platform-cnpg-cluster$/{getline; if ($0 !~ /enabled: "false"/) exit 1}' \
  "$dr_features" \
  || fail "platform-cnpg-cluster must be enabled false (TF owns secrets/Cluster)"
if grep -Fq 'values-dr-host-s3.yaml' "$dr_features"; then
  fail "disaster-recovery-test must not layer values-dr-host-s3.yaml (TF owns Cluster)"
fi
if grep -Fq 'values-dr-recovery.yaml' "$dr_features"; then
  fail "disaster-recovery-test must not layer values-dr-recovery.yaml"
fi
if grep -Eq 'platform-gha-runner|self-hosted-github-runners' "$dr_features"; then
  fail "DR overlay must not enable ARC apps"
fi
grep -Fq 'platform-pocket-id' "$dr_features" \
  || fail "DR overlay must disable platform-pocket-id"
awk '/name: platform-pocket-id$/{getline; if ($0 !~ /enabled: "false"/) exit 1}' \
  "$dr_features" \
  || fail "platform-pocket-id must be enabled false"
awk '/name: app-verdaccio$/{getline; if ($0 !~ /enabled: "true"/) exit 1}' \
  "$dr_features" \
  || fail "app-verdaccio must stay enabled"
grep -Fq 'disaster-recovery-test.yaml' "$dr_prof" \
  || fail "profile must point at disaster-recovery-test.yaml"
root_app="$root/argocd/root-app.yaml"
profile="$root/argocd/profiles/disaster-recovery-test/kustomization.yaml"
rev="$(yq -r '.spec.source.targetRevision' "$root_app")"
branch="${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-$(git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null || true)}}"
# A push to master must ship HEAD: a stale branch pin must never land on master.
# Pre-merge PRs against master may carry the branch pin until the merge commit
# reverts it, so this is checked on master's own runs, not on the PR run.
# (The half-revert case below still fails on master: rev HEAD but a profile pin.)
if [[ "${GITHUB_REF_NAME:-}" == "master" ]]; then
  [[ "$rev" == "HEAD" ]] || fail "root-app.yaml targetRevision must be HEAD on master (got $rev)"
fi
if [[ "$rev" != "HEAD" ]]; then
  [[ "$rev" == "$branch" ]] || fail "root-app.yaml pin ($rev) must equal the branch under test ($branch)"
  grep -Fq "value: $rev" "$profile" || fail "DR profile generator revision must pin $rev"
else
  # HEAD means no branch pin may remain anywhere in the DR profile (half-revert guard).
  ! grep -Eq '(value|targetRevision):[[:space:]]*(refactor|feature|fix|release)/' "$profile" \
    || fail "root-app.yaml is HEAD but the DR profile still pins a branch"
fi
grep -Fq '$patch: delete' "$dr_prof" \
  || fail "disaster-recovery-test must \$patch: delete hermes-roster"
grep -Fq 'name: hermes-roster' "$dr_prof" \
  || fail "delete patch must target hermes-roster"
if grep -Fq 'values-k3d.yaml' "$dr_prof"; then
  fail "disaster-recovery-test must not patch hermes-roster to values-k3d.yaml"
fi

wf="$root/.github/workflows/dr-test.yaml"
[[ -f "$wf" ]] || fail "missing $wf"
if grep -R -E 'postgresql-drsrc|name: postgresql-dr$' "$wf" 2>/dev/null; then
  fail "must not target Cluster postgresql-drsrc/postgresql-dr"
fi
if grep -Eq 'HCLOUD_TOKEN|PG_CONN_STR' "$wf"; then
  fail "dr-test must not use Hetzner or Neon secrets"
fi
grep -Fq 'SOPS_AGE_KEY' "$wf" || fail "dr-test must supply SOPS_AGE_KEY for provision"
if grep -q 'DR_TF_ENV' "$wf"; then
  fail "dr-test must not set DR_TF_ENV_* (env is a per-module literal)"
fi
# Fixed names + serialized runs + lazy-provider guard (2026-11-14 design).
grep -Fq 'cancel-in-progress: false' "$wf" || fail "dr-test must not cancel in-progress runs"
if grep -q 'DR_SOURCE_CLUSTER:' "$wf"; then fail "dr-test must use fixed cluster names"; fi
grep -Fq 'plan -target=module.k8s_source' "$wf" || fail "dr-test must guard lazy provider config"
grep -Fq 'k3d cluster delete k3d-dr-source' "$wf" || fail "dr-test must clean fixed-name clusters"
if grep -Fq 'TS_OAUTH_CLIENT_ID' "$wf"; then
  fail "dr-test must not use TS_OAUTH secrets; Tailscale is host-level on the runner"
fi
if grep -Fq 'userspace-networking' "$wf"; then
  fail "dr-test must use kernel Tailscale (no userspace-networking)"
fi
if grep -Eq 'ALL_PROXY=|socks5h://' "$wf"; then
  fail "dr-test must not export a Tailscale SOCKS proxy"
fi
grep -Eq 'tailscale_operator_enabled[[:space:]]*=[[:space:]]*false' "$dr/main.tf" \
  || fail "DR main.tf must hardcode tailscale_operator_enabled=false (offline)"
grep -Fq 'disaster-recovery-test' "$root/terraform/variables.tf" \
  || fail "argocd_features_profile must allow disaster-recovery-test"
grep -Fq 'GARAGE_S3_PORT' "$wf" || fail "dr-test must set GARAGE_S3_PORT=19091"
grep -Fq 'if: always()' "$wf" || fail "dr-test must tear down clusters if: always()"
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
# Last k3d delete: an early cleanup step may delete leftover clusters before
# provisioning; the teardown must still terraform-destroy before deleting.
k3d_line="$(grep -n 'k3d cluster delete' "$wf" | tail -1 | cut -d: -f1)"
[[ -n "$destroy_line" && -n "$k3d_line" ]] \
  || fail "dr-test must mention destroy and k3d cluster delete"
(( destroy_line < k3d_line )) \
  || fail "dr-test must terraform-destroy before k3d cluster delete"
grep -Fq 'compose.yml' "$wf" || fail "dr-test must tear down garage compose"
grep -Fq 'DR_RESTORE_CLUSTER_NAME: "postgresql"' "$wf" \
  || fail "dr-test must restore serverName postgresql"
grep -Fq 'disaster-recovery-test' "$wf" \
  || fail "dr-test paths must include disaster-recovery-test"
grep -Fq 'values-dr-' "$wf" || fail "dr-test paths must include values-dr-*"

# GitOps base/k3d ownership checks
base_cnpg="$root/argocd/platform/cnpg-cluster/values.yaml"
k3d_cnpg="$root/argocd/platform/cnpg-cluster/values-k3d.yaml"
[[ -f "$base_cnpg" && -f "$k3d_cnpg" ]] || fail "missing CNPG values.yaml / values-k3d.yaml"
grep -Eq '^  enabled: false' "$base_cnpg" || fail "base cnpg values must keep backups.enabled false"
grep -Eq '^  enabled: true' "$k3d_cnpg" || fail "k3d cnpg overlay must enable backups"
grep -Fq 'name: postgresql-s3-backup' "$k3d_cnpg" \
  || fail "k3d overlay must use existing Secret postgresql-s3-backup"
grep -Fq 'garage.garage.svc.cluster.local:3900' "$k3d_cnpg" \
  || fail "k3d overlay must use in-cluster Garage endpoint"
grep -Fq 'values-k3d.yaml' "$root/argocd/config/features.k3d.yaml" \
  || fail "features.k3d.yaml must layer values-k3d.yaml"

# Reference overlays may remain on disk; live DR Cluster is TF-owned (Task 2+).
if command -v helm >/dev/null && command -v yq >/dev/null; then
  host_s3="$root/argocd/platform/cnpg-cluster/values-dr-host-s3.yaml"
  rec_vals="$root/argocd/platform/cnpg-cluster/values-dr-recovery.yaml"
  if [[ -f "$host_s3" && -f "$rec_vals" ]]; then
    chart_dir=$(mktemp -d)
    helm pull cnpg/cluster --version 0.8.1 --untar --untardir "$chart_dir" 2>/dev/null \
      || helm pull --repo https://cloudnative-pg.github.io/charts cluster \
        --version 0.8.1 --untar --untardir "$chart_dir"
    helm template postgresql "$chart_dir/cluster" -f "$base_cnpg" -f "$host_s3" \
      >"$chart_dir/dr-src.yaml"
    helm template postgresql "$chart_dir/cluster" -f "$rec_vals" >"$chart_dir/dr-rec.yaml"
    yq -e 'select(.kind=="Cluster") | .spec.backup.barmanObjectStore.endpointURL == "http://host.k3d.internal:19091"' \
      "$chart_dir/dr-src.yaml" >/dev/null \
      || fail "dr-host-s3 helm template must set host Garage endpoint"
    yq -e 'select(.kind=="Cluster") | .spec.bootstrap.recovery != null' \
      "$chart_dir/dr-rec.yaml" >/dev/null \
      || fail "dr-recovery helm template must set bootstrap.recovery"
    rm -rf "$chart_dir"
    pass "cnpg helm template DR host-s3 + recovery (reference overlays)"
  else
    echo "SKIP DR reference overlay helm template (values-dr-* absent)"
  fi
else
  echo "SKIP helm template (helm/yq missing)"
fi

[[ -f "$dr/compose.yml" ]] || fail "missing compose.yml"
grep -Eq 'image:.*dxflrs/garage' "$dr/compose.yml" || fail "compose.yml must use dxflrs/garage"
grep -Fq '${GARAGE_S3_PORT:-19091}:3900' "$dr/compose.yml" \
  || fail "compose.yml must publish configurable GARAGE_S3_PORT"
grep -Fq 'source: garage_toml' "$dr/compose.yml" \
  || fail "compose.yml must mount garage.toml via configs"
grep -Fq 'content:' "$dr/compose.yml" \
  || fail "compose.yml configs.garage_toml must inline content"
grep -Fq 's3_region = "garage"' "$dr/compose.yml" \
  || fail "compose.yml must inline Garage s3_region"
[[ ! -f "$dr/garage.toml" ]] || fail "garage.toml must be removed; config lives in compose.yml"
if grep -Eq 'file:[[:space:]]*\./garage\.toml|[[:space:]]+-[[:space:]]*\./garage\.toml:' \
  "$dr/compose.yml"; then
  fail "compose.yml must not bind-mount or file-ref garage.toml"
fi
[[ -f "$dr/.env" ]] || fail "missing committed examples/disaster-recovery/.env"
for key in GARAGE_RPC_SECRET GARAGE_DEFAULT_ACCESS_KEY GARAGE_DEFAULT_SECRET_KEY \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
  grep -q "^${key}=." "$dr/.env" || fail ".env missing $key"
done
if grep -R -E 'object-store-up|MINIO_|seaweed|SeaweedFS|chrislusf/seaweedfs|\.minio\.env|DR_S3_JSON' \
  "$dr/justfile" "$dr/README.md" 2>/dev/null \
  | grep -v '^Binary'; then
  fail "DR harness must not retain MinIO/Seaweed/object-store-up names"
fi
grep -Fq 'up -d --wait garage' "$jf" || fail "justfile must up -d --wait garage"
grep -Fq 'run --rm garage-init' "$jf" || fail "justfile must run --rm garage-init"
pass "dr host garage compose wiring"

# Tailscale Ingress must gate on tailscale_operator_enabled (DR-without-Tailscale).
grep -Fq 'tailscale_operator_enabled' "$root/terraform/pocket-id.tf" \
  || fail "pocket-id Ingress must gate on tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "pocket_id_tailscale"/,/^}/' \
  "$root/terraform/pocket-id.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "pocket_id_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "homepage_tailscale"/,/^}/' \
  "$root/terraform/homepage.tf" | grep -q 'count' \
  || fail "homepage_tailscale must have count gated on tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "homepage_tailscale"/,/^}/' \
  "$root/terraform/homepage.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "homepage_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "argocd_tailscale"/,/^}/' \
  "$root/terraform/argocd.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "argocd_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "backstage_tailscale"/,/^}/' \
  "$root/terraform/backstage.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "backstage_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "coder_tailscale"/,/^}/' \
  "$root/terraform/coder.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "coder_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "verdaccio_tailscale"/,/^}/' \
  "$root/terraform/verdaccio.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "verdaccio_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "atuin_tailscale"/,/^}/' \
  "$root/terraform/atuin.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "atuin_tailscale count must include tailscale_operator_enabled"

# DR hardcodes the offline posture (Tailscale/others off) as literals in main.tf.
grep -Fq 'tailscale_operator_enabled' "$dr/main.tf" \
  || fail "DR main.tf must pass tailscale_operator_enabled to module.k8s"
grep -Eq 'tailscale_operator_enabled[[:space:]]*=[[:space:]]*false' "$dr/main.tf" \
  || fail "tailscale_operator_enabled must be hardcoded false for DR"
if grep -Fq 'tailscale_operator_enabled' "$dr/variables.tf"; then
  fail "tailscale_operator_enabled must be a literal in main.tf, not a variable"
fi

pass "justfile and full GitOps DR isolation"
