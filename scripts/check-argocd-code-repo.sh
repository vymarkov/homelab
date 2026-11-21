#!/usr/bin/env bash
# ADR-034 phase 2: the code repo URL/revision parameter. Asserts that the Git
# defaults in argocd/bootstrap/ and the Terraform JSON6902 patches agree.
# Offline: yq + grep only.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

appset=argocd/bootstrap/applicationset.yaml
roster=argocd/bootstrap/hermes-roster-applicationset.yaml
url=$(yq -r '.spec.source.repoURL' argocd/root-app.yaml)
fail() { echo "check-argocd-code-repo: $*" >&2; exit 1; }

# Every path Terraform patches must exist in Git (a missing leaf would be added
# silently by `replace`, and a moved parent fails the kustomize build).
for g in 0 1; do
  yq -e ".spec.generators[0].merge.generators[$g].git | (has(\"repoURL\") and has(\"revision\"))" "$appset" >/dev/null \
    || fail "$appset: merge generator $g lacks git.repoURL/revision"
  yq -e ".spec.generators[0].merge.generators[$g].git.repoURL == \"$url\"" "$appset" >/dev/null \
    || fail "$appset: merge generator $g repoURL differs from root-app.yaml"
done
yq -e ".spec.generators[0].merge.generators[0].git.values | ((.codeRepoUrl == \"$url\") and (.codeRevision == \"HEAD\"))" "$appset" >/dev/null \
  || fail "$appset: generator values need codeRepoUrl (root-app URL) and codeRevision HEAD"
yq -e ".spec.generators[0].matrix.generators[0].git | ((.repoURL == \"$url\") and has(\"revision\"))" "$roster" >/dev/null \
  || fail "$roster: matrix generator 0 git.repoURL/revision"
yq -e ".spec.generators[0].matrix.generators[1].list.elements[0] | ((.codeRepoUrl == \"$url\") and (.codeRevision == \"HEAD\"))" "$roster" >/dev/null \
  || fail "$roster: list element 0 needs codeRepoUrl and codeRevision defaults"

# No owner URL literal left inside any templatePatch.
for f in "$appset" "$roster"; do
  if yq -r '.spec.templatePatch' "$f" | grep -q 'github.com/vymarkov'; then
    fail "$f: templatePatch still holds a literal code repo URL"
  fi
done

# Terraform wiring.
grep -q 'var.argocd_github_repo_url' terraform/argocd.tf || fail "argocd.tf must use var.argocd_github_repo_url"
grep -q 'argocd_code_revision_effective' terraform/argocd.tf || fail "argocd.tf must use local.argocd_code_revision_effective"
grep -q 'argocd_code_revision_effective *= *var.argocd_code_revision == "" ? "HEAD" : var.argocd_code_revision' terraform/argocd.tf \
  || fail "argocd_code_revision_effective must fall back to HEAD"
awk '/variable "argocd_code_revision"/,/^}/' terraform/variables.tf | grep -q 'default *= *"HEAD"' \
  || fail 'variables.tf must declare argocd_code_revision with default "HEAD"'
for p in '/spec/generators/0/merge/generators/0/git/repoURL' '/spec/generators/0/merge/generators/0/git/revision' \
  '/spec/generators/0/merge/generators/1/git/repoURL' '/spec/generators/0/merge/generators/1/git/revision' \
  '/spec/generators/0/matrix/generators/0/git/repoURL' '/spec/generators/0/matrix/generators/0/git/revision' \
  '/spec/generators/0/matrix/generators/1/list/elements/0/codeRepoUrl' '/spec/generators/0/matrix/generators/1/list/elements/0/codeRevision'; do
  grep -qF "\"$p\"" terraform/argocd.tf || fail "argocd.tf lacks patch path $p"
done
grep -q 'codeRepoUrl *=' terraform/argocd.tf && grep -q 'codeRevision *=' terraform/argocd.tf \
  || fail "argocd.tf must set codeRepoUrl/codeRevision in the homelab generator values"

echo "ok"
