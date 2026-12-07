#!/usr/bin/env bash
# terraform/ is a reusable module: it must not declare a backend, and live docs
# and scripts must not tell people to run init/plan/apply inside it (#124).
# Usage: check-terraform-module.sh [ROOT]   (default: repo root)
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"
fail=0

# Rule A: no backend block in terraform/*.tf (comment lines are ignored).
shopt -s nullglob
tf_files=(terraform/*.tf)
if ((${#tf_files[@]})); then
  hits=$(grep -HnE '(^|[{;[:space:]])backend[[:space:]]+"' "${tf_files[@]}" |
    grep -vE '^[^:]+:[0-9]+:[[:space:]]*(#|//)' || true)
  if [[ -n $hits ]]; then
    echo "terraform/ must not declare a backend (it is a module):" >&2
    echo "$hits" >&2
    fail=1
  fi
fi

# Rule B: live docs/scripts must not run terraform/ directly.
hits=$(grep -rEn \
  -e 'terraform -chdir=terraform[[:space:]]+(init|plan|apply)\b' \
  -e 'cd terraform[[:space:]]*&&[[:space:]]*terraform[[:space:]]+(init|plan|apply)\b' \
  --include='*.md' --include='*.sh' --include='*.yml' --include='*.yaml' --include='justfile' \
  --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=.terraform \
  --exclude-dir=.worktrees --exclude-dir=.devbox --exclude-dir=.superpowers \
  --exclude-dir=decisions --exclude-dir=superpowers \
  --exclude=CHANGELOG.md --exclude=check-terraform-module.sh \
  --exclude=test-check-terraform-module.sh \
  . || true)
if [[ -n $hits ]]; then
  echo "Do not run init/plan/apply in terraform/; use a root module that consumes it:" >&2
  echo "$hits" >&2
  fail=1
fi

exit "$fail"
