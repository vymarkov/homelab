#!/usr/bin/env bash
# Runs the module's native Terraform tests (terraform/tests/*.tftest.hcl): plan only, every
# provider mocked, no cluster and no credentials. `init -backend=false` is a local test
# setup (the module has no backend), not a deployment. Needs terraform >= 1.9 and network
# access for the provider download on the first run.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tf="$root/terraform"

[[ -d "$tf/.terraform" ]] || terraform -chdir="$tf" init -backend=false -input=false >/dev/null
terraform -chdir="$tf" test -no-color
