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
# ADR-040: overlay keys default off in Git (Terraform replaces the whole map).
yq -e '.spec.generators[0].merge.generators[0].git.values | ((.overlayRepoUrl == "") and (.overlayRevision == "HEAD") and (.overlayPath == "overlay"))' "$appset" >/dev/null \
  || fail "$appset: generator values need overlayRepoUrl \"\", overlayRevision HEAD, overlayPath overlay"
# ADR-052: public default stays on SopsSecrets until a consumer turns ESO on.
yq -e '.spec.generators[0].merge.generators[0].git.values | ((.secretsBackend == "sops") and (.esoSopsCutover == "false"))' "$appset" >/dev/null \
  || fail "$appset: generator values need secretsBackend sops and esoSopsCutover false"
yq -e ".spec.generators[0].matrix.generators[0].git | ((.repoURL == \"$url\") and has(\"revision\"))" "$roster" >/dev/null \
  || fail "$roster: matrix generator 0 git.repoURL/revision"
yq -e ".spec.generators[0].matrix.generators[1].list.elements[0] | ((.codeRepoUrl == \"$url\") and (.codeRevision == \"HEAD\"))" "$roster" >/dev/null \
  || fail "$roster: list element 0 needs codeRepoUrl and codeRevision defaults"

# No owner URL literal left inside any templatePatch.
for f in "$appset" "$roster"; do
  if yq -r '.spec.templatePatch' "$f" | grep -qF "$url"; then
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
grep -q 'secretsBackend *=' terraform/argocd.tf && grep -q 'esoSopsCutover *=' terraform/argocd.tf \
  || fail "argocd.tf must set secretsBackend/esoSopsCutover in the homelab generator values"

# Build for real: take every code-repo patch path from argocd.tf, apply it as a
# JSON6902 replace on `kustomize build argocd/bootstrap`, then assert that no
# generator is left on its Git default. A path that moved makes the build fail
# (replace needs an existing key); a generator without a patch keeps the old URL.
command -v kustomize >/dev/null || fail "kustomize is required on PATH"
# kustomize refuses absolute resource paths, so the temp dir lives inside the repo.
work=$(mktemp -d "$root/scripts/.kcheck.XXXXXX")
trap 'rm -rf "$work"' EXIT
test_url=https://example.test/code.git
test_rev=v9.9.9
ops() { # $1 = ApplicationSet name, $2 = path prefix
  grep -oE '"/spec/generators/0/[^"]+"' terraform/argocd.tf | tr -d '"' | sort -u | grep "^$2" |
    grep -E '/(git/repoURL|git/revision|codeRepoUrl|codeRevision)$' |
    while read -r path; do
      case "$path" in
        */repoURL | */codeRepoUrl) v=$test_url ;;
        *) v=$test_rev ;;
      esac
      printf -- '- op: replace\n  path: %s\n  value: %s\n' "$path" "$v"
    done
}
{
  printf 'resources:\n  - ../../argocd/bootstrap\npatches:\n'
  for pair in "homelab:/spec/generators/0/merge" "hermes-roster:/spec/generators/0/matrix"; do
    name=${pair%%:*}
    printf '  - target: {group: argoproj.io, kind: ApplicationSet, name: %s}\n    patch: |-\n' "$name"
    ops "$name" "${pair#*:}" | sed 's/^/      /'
  done
} >"$work/kustomization.yaml"
kustomize build "$work" >"$work/out.yaml" || fail "kustomize build with the argocd.tf patch paths failed"
for f in homelab hermes-roster; do
  yq "select(.kind == \"ApplicationSet\" and .metadata.name == \"$f\")" "$work/out.yaml" >"$work/$f.yaml"
done
yq -e '[.spec.generators[0].merge.generators[].git | ((.repoURL == "'$test_url'") and (.revision == "'$test_rev'"))] | all' "$work/homelab.yaml" >/dev/null \
  || fail "a homelab generator is not overridden by the argocd.tf patches"
yq -e '.spec.generators[0].matrix.generators[0].git | ((.repoURL == "'$test_url'") and (.revision == "'$test_rev'"))' "$work/hermes-roster.yaml" >/dev/null \
  || fail "the hermes-roster git generator is not overridden by the argocd.tf patches"
yq -e '.spec.generators[0].matrix.generators[1].list.elements[0] | ((.codeRepoUrl == "'$test_url'") and (.codeRevision == "'$test_rev'"))' "$work/hermes-roster.yaml" >/dev/null \
  || fail "the hermes-roster list element is not overridden by the argocd.tf patches"


# ADR-040: consumer overlay inputs and wiring.
for v in 'argocd_overlay_repo_url:""' 'argocd_overlay_revision:"HEAD"' 'argocd_overlay_path:"overlay"' 'argocd_overlay_apps:\[\]'; do
  name=${v%%:*}
  def=${v#*:}
  awk "/variable \"$name\"/,/^}/" terraform/variables.tf | grep -q "default *= *$def" \
    || fail "variables.tf must declare $name with default $def"
done
awk '/variable "argocd_overlay_apps"/,/^}/' terraform/variables.tf | grep -q 'var.argocd_overlay_repo_url' \
  || fail "argocd_overlay_apps must be validated against argocd_overlay_repo_url"
for k in 'overlayRepoUrl *=' 'overlayRevision *=' 'overlayPath *=' 'overlayValues *= *"true"' 'local.argocd_overlay_ops' \
  'resource "kubernetes_secret_v1" "argocd_repo_overlay"' 'argocd_overlay_revision_effective *= *var.argocd_overlay_revision == "" \? "HEAD" : var.argocd_overlay_revision'; do
  grep -qE "$k" terraform/argocd.tf || fail "argocd.tf lacks: $k"
done
# The list generator op appends to the homelab merge (same path as the enable
# overrides); a moved merge path fails this build.
mkdir "$work/overlay"
cat >"$work/overlay/kustomization.yaml" <<'EOF'
resources:
  - ../../../argocd/bootstrap
patches:
  - target: {group: argoproj.io, kind: ApplicationSet, name: homelab}
    patch: |-
      - op: add
        path: /spec/generators/0/merge/generators/-
        value: {list: {elements: [{name: app-x, overlayValues: "true"}]}}
EOF
grep -qF '"/spec/generators/0/merge/generators/-"' terraform/argocd.tf || fail "argocd.tf lacks the merge append path"
kustomize build "$work/overlay" | yq -e 'select(.metadata.name == "homelab") | (.spec.generators[0].merge.generators | length) == 3' >/dev/null \
  || fail "overlay list generator does not land in the homelab merge"

echo "ok"
