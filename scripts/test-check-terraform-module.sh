#!/usr/bin/env bash
# Fixture tests for scripts/check-terraform-module.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
guard="$root/scripts/check-terraform-module.sh"
failed=0

# run_case <name> <expected-exit> <relative-path> <content>
run_case() {
  local name=$1 want=$2 path=$3 content=$4 tmp got
  tmp=$(mktemp -d)
  mkdir -p "$tmp/terraform" "$tmp/$(dirname "$path")"
  printf 'resource "null_resource" "x" {}\n' >"$tmp/terraform/main.tf"
  printf '%s\n' "$content" >"$tmp/$path"
  got=0
  bash "$guard" "$tmp" >/dev/null 2>&1 || got=$?
  rm -rf "$tmp"
  if [[ $got -eq $want ]]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (want exit $want, got $got)"
    failed=1
  fi
}

run_case clean 0 README.md $'terraform -chdir=terraform validate\nterraform -chdir=terraform fmt'
run_case backend_block 1 terraform/backend.tf 'terraform { backend "pg" {} }'
run_case backend_block_multiline 1 terraform/backend.tf $'terraform {\n  backend "pg" {}\n}'
run_case commented_backend 0 terraform/main.tf '# backend "pg" {}'
run_case doc_plan 1 README.md 'terraform -chdir=terraform plan'
run_case doc_cd_init 1 x.sh 'cd terraform && terraform init'
run_case historical_doc 0 docs/decisions/ADR-1.md 'terraform -chdir=terraform apply'

exit "$failed"
