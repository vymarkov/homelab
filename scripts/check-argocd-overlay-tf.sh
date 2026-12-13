#!/usr/bin/env bash
# ADR-040: evaluates the Terraform overlay locals and the input validation with
# `terraform console` (no cluster, no state). Needs terraform on PATH and
# network for the first `init`.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tf="$root/terraform"
fail() { echo "check-argocd-overlay-tf: $*" >&2; exit 1; }

# The code repo Secret must send argocd_repo_username: a literal there would
# leave the input dead, and no console expression can see a resource.
grep -q 'username = var.argocd_repo_username' "$tf/argocd.tf" || fail "the code repo Secret in terraform/argocd.tf must use var.argocd_repo_username"

[[ -d "$tf/.terraform" ]] || terraform -chdir="$tf" init -backend=false -input=false >/dev/null

# Print the value of one expression for the given -var flags (last line,
# colours stripped). Exit status is terraform's.
eval_tf() {
  local expr="$1"
  shift
  printf '%s\n' "$expr" | terraform -chdir="$tf" console "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'
}
expect() { # expect <expected> <expr> [-var ...]
  local want="$1" expr="$2" got
  shift 2
  got=$(eval_tf "$expr" "$@" | tail -1) || true
  [[ "$got" == "$want" ]] || fail "$expr with [$*]: want $want, got $got"
}

values='yamldecode(local.argocd_root_kustomize_patches[0].patch)[0].value'
code=https://github.com/vymarkov/homelab.git

# Input validation: listed apps need a repo URL.
if out=$(eval_tf 'local.argocd_overlay_active' -var 'argocd_overlay_apps=["a"]'); then
  fail "argocd_overlay_apps without argocd_overlay_repo_url must fail validation"
fi
grep -q 'argocd_overlay_apps needs argocd_overlay_repo_url' <<<"$out" || fail "unexpected validation error: $out"

# Off by default; URL alone does not switch it on.
expect false 'local.argocd_overlay_active'
expect 0 'length(local.argocd_overlay_ops)'
expect false 'local.argocd_overlay_active' -var 'argocd_overlay_repo_url=https://github.com/me/o.git'
expect '""' "$values.overlayRepoUrl"
expect '"HEAD"' "$values.overlayRevision"
expect '"overlay"' "$values.overlayPath"

# Path is trimmed, empty revision renders HEAD.
expect '"a/b"' "$values.overlayPath" -var 'argocd_overlay_path=/a/b/'
expect '"HEAD"' "$values.overlayRevision" -var 'argocd_overlay_revision='

# Listed apps: one list generator, sorted, marker overlayValues.
on=(-var 'argocd_overlay_repo_url=https://github.com/me/o.git' -var 'argocd_overlay_apps=["b","a"]')
expect true 'local.argocd_overlay_active' "${on[@]}"
expect '"a,b"' 'join(",", [for e in local.argocd_overlay_ops[0].value.list.elements : e.name])' "${on[@]}"
expect '"true"' 'local.argocd_overlay_ops[0].value.list.elements[0].overlayValues' "${on[@]}"
expect '"/spec/generators/0/merge/generators/-"' 'local.argocd_overlay_ops[0].path' "${on[@]}"

# repo-overlay Secret: only with a token, only for a GitHub HTTPS URL other
# than the code repo, so the GitHub token never goes to another host.
secret() { # secret <want> <overlay url> [token]
  expect "$1" 'nonsensitive(local.argocd_overlay_repo_secret_enabled)' -var 'argocd_enabled=true' \
    -var "argocd_github_token=${3-t}" -var "argocd_overlay_repo_url=$2" -var 'argocd_overlay_apps=["a"]'
}
secret true https://github.com/me/overlay.git
secret true https://GitHub.com/me/overlay.git
secret false https://github.com/me/overlay.git ''
secret false "$code"
secret false "${code%.git}"
secret false https://git.example.com/me/overlay.git
secret false git@github.com:me/overlay.git
secret false https://github.com.evil.example/me/overlay.git

# Code repo credential username: GitHub's default, never blank.
expect '"x-access-token"' 'var.argocd_repo_username'
expect '"oauth2"' 'var.argocd_repo_username' -var 'argocd_repo_username=oauth2'
# terraform console can exit 0 with a validation error on screen; read the text.
out=$(eval_tf 'var.argocd_repo_username' -var 'argocd_repo_username= ' || true)
grep -q 'argocd_repo_username must not be empty' <<<"$out" || fail "a blank argocd_repo_username must fail validation, got: $out"

echo "ok"
