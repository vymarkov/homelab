#!/usr/bin/env bash
# Offline ADR-026 overlay checks (Decision 31). yq + kustomize/kubectl + go.
# No secrets, no cluster.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

against="${CHECK_FEATURES_AGAINST:-origin/master}"
run_against=1
if [[ "${1:-}" == "--against" ]]; then
  against="${2:?--against REF}"
elif [[ "${1:-}" == "--no-against" ]]; then
  run_against=0
fi

features=argocd/config/features.yaml
render_pkg=scripts/homepage-appset-render

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "$1 is required on PATH" >&2
    exit 1
  }
}

need yq
if ! command -v kustomize >/dev/null 2>&1 && ! command -v kubectl >/dev/null 2>&1; then
  echo "kustomize or kubectl is required on PATH" >&2
  exit 1
fi

kustomize_build() {
  if command -v kustomize >/dev/null 2>&1; then
    kustomize build "$1"
  else
    kubectl kustomize "$1"
  fi
}

is_seq() {
  local tag
  tag=$(yq -r 'tag' "$1")
  [[ "$tag" == "!!seq" ]]
}

unique_names() {
  local file="$1" label="$2" dups
  dups=$(yq -r '.[].name // ""' "$file" | sed '/^$/d' | sort | uniq -d)
  if [[ -n "$dups" ]]; then
    echo "$label: duplicate name(s): $dups" >&2
    return 1
  fi
  return 0
}

# Overlay schema (Decision 31.1). Returns 0 on success. Uses the reviewer's
# yq grouping so enabled "true"/"false" are not rejected (operator precedence).
check_overlay_file() {
  local overlay="$1"
  local extra_keys missing_keys bad_enabled bad_vf overlay_names n
  if ! is_seq "$overlay"; then
    echo "$overlay must be a YAML list" >&2
    return 1
  fi
  unique_names "$overlay" "$overlay" || return 1

  if [[ $(yq -r 'length' "$overlay") -gt 0 ]]; then
    extra_keys=$(yq -r '.[] | keys | .[]' "$overlay" | sort -u | grep -Ev '^(name|enabled|valueFiles)$' || true)
    if [[ -n "$extra_keys" ]]; then
      echo "$overlay: overlay entries may only have keys name, enabled, and optional valueFiles; extra: $extra_keys" >&2
      return 1
    fi
    missing_keys=$(yq -r '.[] | select((has("name") | not) or (has("enabled") | not)) | .name // "<unnamed>"' "$overlay")
    if [[ -n "$missing_keys" ]]; then
      echo "$overlay: overlay entries need both name and enabled: $missing_keys" >&2
      return 1
    fi
    bad_enabled=$(yq -r '.[] | select(((.enabled | tag) != "!!str") or ((.enabled != "true") and (.enabled != "false"))) | .name + "=" + (.enabled | tostring)' "$overlay")
    if [[ -n "$bad_enabled" ]]; then
      echo "$overlay: enabled must be the string \"true\" or \"false\": $bad_enabled" >&2
      return 1
    fi
    # valueFiles: optional list of non-empty strings (basenames only, no slashes).
    # yq 4.52.2 lexes if/then/else as invalid; select() is equivalent. Extra
    # parens around the or-chain: this yq binds `or` looser than `|`.
    bad_vf=$(
      yq -r '
        .[]
        | select(has("valueFiles") and ((.valueFiles | type) != "!!seq"))
        | .name + ": valueFiles must be a list"
      ' "$overlay"
      yq -r '
        .[]
        | select(has("valueFiles") and ((.valueFiles | type) == "!!seq"))
        | select(
            [.valueFiles[]
              | ((tag != "!!str") or (. == "") or (. | contains("/")) or (. | contains("\\")))
            ]
            | any
          )
        | .name + ": bad valueFiles entry"
      ' "$overlay"
    )
    if [[ -n "$bad_vf" ]]; then
      echo "$overlay: $bad_vf" >&2
      return 1
    fi
  fi

  overlay_names=$(yq -r '.[].name // ""' "$overlay" | sed '/^$/d' | sort)
  while IFS= read -r n; do
    [[ -z "$n" ]] && continue
    if ! grep -qxF "$n" <<<"$base_names"; then
      echo "$overlay: name $n is not in $features (Argo would drop it)" >&2
      return 1
    fi
  done <<<"$overlay_names"
  return 0
}

expect_overlay_ok() {
  local file="$1"
  if ! check_overlay_file "$file"; then
    echo "fixture should pass: $file" >&2
    exit 1
  fi
}

expect_overlay_fail() {
  local file="$1"
  local needle="$2"
  local err status
  set +e
  err=$(check_overlay_file "$file" 2>&1)
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    echo "fixture should fail: $file" >&2
    exit 1
  fi
  if ! grep -Fq "$needle" <<<"$err"; then
    echo "fixture $file: expected message containing: $needle" >&2
    echo "got: $err" >&2
    exit 1
  fi
}

if [[ ! -f "$features" ]]; then
  echo "missing $features" >&2
  exit 1
fi
if ! is_seq "$features"; then
  echo "$features must be a YAML list" >&2
  exit 1
fi
unique_names "$features" "$features" || exit 1

base_names=$(yq -r '.[].name' "$features" | sort)

# Fixtures assume app-atuin stays a name in argocd/config/features.yaml.
fixtures=scripts/testdata/features-overlays
expect_overlay_ok "$fixtures/valid.yaml"
expect_overlay_ok "$fixtures/valuefiles-ok.yaml"
expect_overlay_ok "$fixtures/valuefiles-two-ok.yaml"
expect_overlay_ok "$fixtures/valuefiles-two-exist.yaml"
expect_overlay_ok "$fixtures/valuefiles-second-missing.yaml"
expect_overlay_fail "$fixtures/unknown-name.yaml" "is not in $features"
expect_overlay_fail "$fixtures/extra-key.yaml" "may only have keys name, enabled, and optional valueFiles"
expect_overlay_fail "$fixtures/boolean-enabled.yaml" 'enabled must be the string "true" or "false"'
expect_overlay_fail "$fixtures/duplicate-name.yaml" "duplicate name(s): app-atuin"
expect_overlay_fail "$fixtures/missing-enabled.yaml" "need both name and enabled"
expect_overlay_fail "$fixtures/valuefiles-bad-type.yaml" "valueFiles must be a list"
echo "overlay fixtures ok"

shopt -s nullglob
overlays=(argocd/config/features.*.yaml)
shopt -u nullglob
if [[ ${#overlays[@]} -eq 0 ]]; then
  echo "no overlay files argocd/config/features.*.yaml" >&2
  exit 1
fi

# Live overlays only: each valueFiles basename must exist under the app's
# valuesPath from base features.yaml. Fixture schema checks skip this.
# yq 4.52.2 has no --arg and `.name as $n` rebinds `.` to the parent seq.
# One TSV pair per file: `[.name, .valueFiles[]] | @tsv` collapses 2+
# basenames onto one row, so `read name basename` skipped the rest.
check_live_valuefiles_exist() {
  local overlay="$1"
  local name basename valuesPath
  while IFS=$'\t' read -r name basename; do
    [[ -z "$name" && -z "$basename" ]] && continue
    valuesPath=$(NAME="$name" yq -r '.[] | select(.name == strenv(NAME)) | .valuesPath // ""' "$features")
    if [[ -z "$valuesPath" ]]; then
      echo "$overlay: $name valueFiles requires valuesPath in $features" >&2
      return 1
    fi
    if [[ ! -f "$valuesPath/$basename" ]]; then
      echo "$overlay: $name valueFiles $basename not found at $valuesPath/$basename" >&2
      return 1
    fi
  # Prefer [@tsv] so older yq still emits a real tab (literal "\t" in + is not portable).
  done < <(yq -r '.[] | select(has("valueFiles")) | .name as $n | .valueFiles[] | [$n, .] | @tsv' "$overlay")
}

expect_live_valuefiles_ok() {
  local file="$1"
  if ! check_live_valuefiles_exist "$file"; then
    echo "fixture should pass existence: $file" >&2
    exit 1
  fi
}

expect_live_valuefiles_fail() {
  local file="$1"
  local needle="$2"
  local err status
  set +e
  err=$(check_live_valuefiles_exist "$file" 2>&1)
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    echo "fixture should fail existence: $file" >&2
    exit 1
  fi
  if ! grep -Fq "$needle" <<<"$err"; then
    echo "fixture $file: expected message containing: $needle" >&2
    echo "got: $err" >&2
    exit 1
  fi
}

expect_live_valuefiles_ok "$fixtures/valuefiles-two-exist.yaml"
expect_live_valuefiles_fail "$fixtures/valuefiles-missing-file.yaml" "not found"
expect_live_valuefiles_fail "$fixtures/valuefiles-second-missing.yaml" "not found"

for overlay in "${overlays[@]}"; do
  check_overlay_file "$overlay" || exit 1
  check_live_valuefiles_exist "$overlay" || exit 1
done

merge_enabled() {
  local base_file="$1" overlay_file="$2"
  BASE_FILE="$base_file" OV_FILE="$overlay_file" yq -n -o=json '
    load(strenv(BASE_FILE)) as $base |
    load(strenv(OV_FILE)) as $over |
    $base | map(. as $item | $item * (($over | map(select(.name == $item.name))[0]) // {})) |
    map(select(.enabled == "true")) | sort_by(.name)
  '
}

enabled_from_file() {
  yq -o=json '[.[] | select(.enabled == "true")] | sort_by(.name)' "$1"
}

echo "effective enabled apps:"
base_enabled=$(enabled_from_file "$features")
prod_after=$(merge_enabled "$features" argocd/config/features.prod.yaml)
# Prod may add app-verdaccio (ADR-026) and ARC apps (ADR-027) vs base.
_prod_allowed='["app-verdaccio", "app-onetimesecret-database", "app-onetimesecret-secrets", "app-onetimesecret", "platform-gha-runner-scale-set-controller", "self-hosted-github-runners"]'
if ! diff -u \
  <(echo "$base_enabled" | yq -P 'sort_by(.name) | map(sort_keys(.))') \
  <(echo "$prod_after" | yq -P 'map(select(.name != "app-verdaccio" and .name != "app-onetimesecret-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners")) | sort_by(.name) | map(sort_keys(.))'); then
  echo "prod changed existing app fields vs base (aside from allowed extras)" >&2
  exit 1
fi
echo "$prod_after" | yq -e '.[] | select(.name == "app-verdaccio")' >/dev/null || {
  echo "prod must enable app-verdaccio" >&2
  exit 1
}
_prod_cmp=$(mktemp -d)
echo "$base_enabled" >"$_prod_cmp/base.json"
echo "$prod_after" >"$_prod_cmp/prod.json"
echo "$_prod_allowed" >"$_prod_cmp/allowed.json"
yq -n -o=json '
  (load("'"$_prod_cmp/prod.json"'") | map(.name)) - (load("'"$_prod_cmp/base.json"'") | map(.name))
' >"$_prod_cmp/extras.json"
if [[ "$(yq -n 'load("'"$_prod_cmp/extras.json"'") - load("'"$_prod_cmp/allowed.json"'") | length')" -ne 0 ]]; then
  echo "prod extras vs base must be a subset of $_prod_allowed; got: $(cat "$_prod_cmp/extras.json")" >&2
  rm -rf "$_prod_cmp"
  exit 1
fi
rm -rf "$_prod_cmp"
yq -r '.[] | .name' <<<"$prod_after" | sed 's/^/  prod: /'
k3d_after=$(merge_enabled "$features" argocd/config/features.k3d.yaml)
yq -r '.[] | .name' <<<"$k3d_after" | sed 's/^/  k3d: /'

k3d_cnpg_vf=$(echo "$k3d_after" | yq -r '.[] | select(.name == "platform-cnpg-cluster-helm") | (.valueFiles // [])[]')
if [[ "$k3d_cnpg_vf" != *values-k3d.yaml* ]]; then
  echo "k3d platform-cnpg-cluster-helm must layer values-k3d.yaml; got: ${k3d_cnpg_vf:-<none>}" >&2
  exit 1
fi
prod_cnpg_vf=$(echo "$prod_after" | yq -r '.[] | select(.name == "platform-cnpg-cluster-helm") | (.valueFiles // [])[]')
if [[ "$prod_cnpg_vf" == *values-k3d.yaml* ]]; then
  echo "prod platform-cnpg-cluster-helm must not layer values-k3d.yaml" >&2
  exit 1
fi

dr_test_after=$(merge_enabled "$features" argocd/config/disaster-recovery-test.yaml)
# merge_enabled keeps only enabled=="true"; disabled apps are absent.
for _dr_cnpg_app in platform-cnpg-cluster-helm platform-cnpg-cluster; do
  _ov_en=$(yq -r \
    ".[] | select(.name == \"${_dr_cnpg_app}\") | .enabled" \
    argocd/config/disaster-recovery-test.yaml)
  if [[ "$_ov_en" != "false" ]]; then
    echo "disaster-recovery-test.yaml ${_dr_cnpg_app} must be enabled false (TF owns Cluster); got: ${_ov_en:-<none>}" >&2
    exit 1
  fi
  _merged_en=$(echo "$dr_test_after" | yq -r \
    ".[] | select(.name == \"${_dr_cnpg_app}\") | .enabled")
  if [[ -n "$_merged_en" ]]; then
    echo "disaster-recovery-test merged enabled set must omit ${_dr_cnpg_app}; got enabled=${_merged_en}" >&2
    exit 1
  fi
done

# Bootstrap may render multiple ApplicationSets (homelab + hermes-roster).
# Features-overlay checks apply only to the homelab ApplicationSet.
appset_from_build() {
  local name="$1"
  yq -N "select(.kind == \"ApplicationSet\" and .metadata.name == \"$name\")"
}

overlay_path_from_build() {
  yq -r '.spec.generators[0].merge.generators[1].git.files[0].path'
}

base_path_from_build() {
  yq -r '.spec.generators[0].merge.generators[0].git.files[0].path'
}

hermes_profile_values_from_build() {
  yq -r '.spec.generators[0].matrix.generators[1].list.elements[0].profileValues'
}

prod_build_all=$(kustomize_build argocd/bootstrap)
k3d_build_all=$(kustomize_build argocd/profiles/k3d)
prod_build=$(echo "$prod_build_all" | appset_from_build homelab)
k3d_build=$(echo "$k3d_build_all" | appset_from_build homelab)
prod_hermes=$(echo "$prod_build_all" | appset_from_build hermes-roster)
k3d_hermes=$(echo "$k3d_build_all" | appset_from_build hermes-roster)

if [[ -z "$(echo "$prod_build" | yq -r '.metadata.name // ""')" ]]; then
  echo "kustomize build argocd/bootstrap must include ApplicationSet/homelab" >&2
  exit 1
fi
if [[ -z "$(echo "$prod_hermes" | yq -r '.metadata.name // ""')" ]]; then
  echo "kustomize build argocd/bootstrap must include ApplicationSet/hermes-roster" >&2
  exit 1
fi
if [[ -z "$(echo "$k3d_hermes" | yq -r '.metadata.name // ""')" ]]; then
  echo "kustomize build argocd/profiles/k3d must include ApplicationSet/hermes-roster" >&2
  exit 1
fi

prod_overlay_path=$(echo "$prod_build" | overlay_path_from_build)
k3d_overlay_path=$(echo "$k3d_build" | overlay_path_from_build)
if [[ "$prod_overlay_path" != "argocd/config/features.prod.yaml" ]]; then
  echo "prod kustomize overlay path is $prod_overlay_path" >&2
  exit 1
fi
if [[ "$k3d_overlay_path" != "argocd/config/features.k3d.yaml" ]]; then
  echo "k3d kustomize overlay path is $k3d_overlay_path" >&2
  exit 1
fi
if [[ "$(echo "$prod_build" | base_path_from_build)" != "argocd/config/features.yaml" ]]; then
  echo "prod kustomize base path is wrong" >&2
  exit 1
fi

dr_test_build_all=$(kustomize_build argocd/profiles/disaster-recovery-test)
dr_test_build=$(echo "$dr_test_build_all" | appset_from_build homelab)
dr_test_hermes=$(echo "$dr_test_build_all" | appset_from_build hermes-roster)

dr_test_overlay_path=$(echo "$dr_test_build" | overlay_path_from_build)
if [[ "$dr_test_overlay_path" != "argocd/config/disaster-recovery-test.yaml" ]]; then
  echo "disaster-recovery-test kustomize overlay path is $dr_test_overlay_path" >&2
  exit 1
fi
if [[ -n "$(echo "$dr_test_hermes" | yq -r '.metadata.name // ""')" ]]; then
  echo "disaster-recovery-test must delete ApplicationSet/hermes-roster" >&2
  exit 1
fi

prod_hermes_values=$(echo "$prod_hermes" | hermes_profile_values_from_build)
k3d_hermes_values=$(echo "$k3d_hermes" | hermes_profile_values_from_build)
if [[ "$prod_hermes_values" != "values-prod.yaml" ]]; then
  echo "prod hermes-roster profileValues is $prod_hermes_values (want values-prod.yaml)" >&2
  exit 1
fi
if [[ "$k3d_hermes_values" != "values-k3d.yaml" ]]; then
  echo "k3d hermes-roster profileValues is $k3d_hermes_values (want values-k3d.yaml)" >&2
  exit 1
fi

# k3d vs prod homelab ApplicationSet differs only in the overlay file path.
if ! diff -u \
  <(echo "$prod_build" | yq -P 'sort_keys(..)') \
  <(echo "$k3d_build" | yq -P 'sort_keys(..)' | sed "s#argocd/config/features.k3d.yaml#argocd/config/features.prod.yaml#"); then
  echo "k3d homelab ApplicationSet must differ from prod only in the overlay path" >&2
  exit 1
fi

# DR test profile vs prod: overlay path + optional pre-merge git revision pin.
normalize_dr_appset() {
  yq -P 'sort_keys(..)' \
    | sed -e "s#argocd/config/disaster-recovery-test.yaml#argocd/config/features.prod.yaml#" \
      -e 's#revision: refactor/examples-dr#revision: HEAD#'
}
if ! diff -u \
  <(echo "$prod_build" | yq -P 'sort_keys(..)') \
  <(echo "$dr_test_build" | normalize_dr_appset); then
  echo "disaster-recovery-test homelab ApplicationSet must differ from prod only in overlay path / pre-merge revision pin" >&2
  exit 1
fi

# k3d vs prod hermes-roster differs only in profileValues.
if ! diff -u \
  <(echo "$prod_hermes" | yq -P 'sort_keys(..)') \
  <(echo "$k3d_hermes" | yq -P 'sort_keys(..)' | sed 's#values-k3d.yaml#values-prod.yaml#'); then
  echo "k3d hermes-roster ApplicationSet must differ from prod only in profileValues" >&2
  exit 1
fi

# Positive valueFiles render assertion (ADR-026): a synthetic app-atuin item
# with valueFiles: [values.yaml] must yield base + overlay entries. Command:
#   (cd scripts/homepage-appset-render && go run . PATCH.yaml ITEM.yaml)
need go
vf_tmp=$(mktemp -d)
echo "$prod_build" | yq -r '.spec.templatePatch' >"$vf_tmp/patch.yaml"
NAME=app-atuin yq -r '.[] | select(.name == strenv(NAME))' "$features" >"$vf_tmp/item.yaml"
yq -i '.valueFiles = ["values.yaml"]' "$vf_tmp/item.yaml"
# Base git generator values (ADR-035), as the controller merges them in.
yq -i '.values = {"baseDomain": "example.test", "tsSuffix": "-w1", "cloudflarePublicEnabled": "false", "publicDomain": "", "atuinPublicSubdomain": "", "cloudflareAccountId": "", "pocketIdClients": "", "pocketIdStoreClientSecret": "true", "codeRepoUrl": "https://example.invalid/code.git", "codeRevision": "HEAD", "overlayRepoUrl": "", "overlayRevision": "HEAD", "overlayPath": "overlay", "secretsBackend": "sops", "esoSopsCutover": "false"}' "$vf_tmp/item.yaml"
(cd "$render_pkg" && go run . "$vf_tmp/patch.yaml" "$vf_tmp/item.yaml") >"$vf_tmp/out.yaml"
vf_paths=$(yq -r '.spec.sources[0].helm.valueFiles[]' "$vf_tmp/out.yaml" | grep -c '^\$values/argocd/apps/atuin/' || true)
if [[ "$vf_paths" -ne 2 ]]; then
  echo "templatePatch with valueFiles must list two \$values/argocd/apps/atuin/ entries; got $vf_paths:" >&2
  yq -r '.spec.sources[0].helm.valueFiles[]' "$vf_tmp/out.yaml" >&2 || true
  rm -rf "$vf_tmp"
  exit 1
fi
# Without valueFiles: exactly one entry.
yq -i 'del(.valueFiles)' "$vf_tmp/item.yaml"
(cd "$render_pkg" && go run . "$vf_tmp/patch.yaml" "$vf_tmp/item.yaml") >"$vf_tmp/out1.yaml"
if [[ "$(yq -r '.spec.sources[0].helm.valueFiles | length' "$vf_tmp/out1.yaml")" -ne 1 ]]; then
  echo "templatePatch without valueFiles must list exactly one valueFiles entry" >&2
  rm -rf "$vf_tmp"
  exit 1
fi
rm -rf "$vf_tmp"
echo "templatePatch valueFiles render ok (app-atuin: 2 entries with valueFiles, 1 without)"

if [[ "$run_against" -eq 0 ]]; then
  echo "ok (skipped --against)"
  exit 0
fi

if ! git cat-file -e "${against}:argocd/config/features.yaml" 2>/dev/null; then
  echo "cannot read ${against}:argocd/config/features.yaml (fetch that ref, or pass --no-against)" >&2
  exit 1
fi

need go
need git

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

git show "${against}:argocd/config/features.yaml" >"$tmpdir/master-features.yaml"
git show "${against}:argocd/config/features.prod.yaml" >"$tmpdir/master-prod-overlay.yaml"
git show "${against}:argocd/config/features.k3d.yaml" >"$tmpdir/master-k3d-overlay.yaml"
git show "${against}:argocd/bootstrap/applicationset.yaml" >"$tmpdir/master-appset.yaml"

before=$(merge_enabled "$tmpdir/master-features.yaml" "$tmpdir/master-k3d-overlay.yaml")
master_prod=$(merge_enabled "$tmpdir/master-features.yaml" "$tmpdir/master-prod-overlay.yaml")
after_from_build() {
  local built="$1"
  local base_path overlay_path
  base_path=$(echo "$built" | base_path_from_build)
  overlay_path=$(echo "$built" | overlay_path_from_build)
  merge_enabled "$base_path" "$overlay_path"
}

prod_items=$(after_from_build "$prod_build")
k3d_items=$(after_from_build "$k3d_build")

# Prod may add ARC apps (ADR-027) vs ${against} prod merge (Verdaccio already
# on master prod). Field equality drops those two names on both sides: once
# they exist on master, filtering only current prod is a false diff.
# ADR-035: homepage.href (literal tailnet) became homepage.host. Map the
# ${against} side the same way; a no-op once ${against} carries host.
adr035_items='map(with(select(.homepage.href != null); .homepage |= with_entries(select(.key == "href") |= {"key": "host", "value": (.value | sub("^https://"; "") | sub("[.].*$"; ""))})))'
# #119: the five separate *-secrets Applications moved into their app rows (secretsPath),
# so ${against} still has them and the current tree does not; drop them from the master side.
# The current side loses secretsPath (asserted in check-homepage-appset.sh) and app-atuin's
# createNamespace (its Namespace is now declared in argocd/bootstrap/namespaces.yaml).
secrets_removed='map(select(.name != "app-atuin-secrets" and .name != "platform-pocket-id-secrets" and .name != "platform-coder-secrets" and .name != "app-backstage-secrets" and .name != "app-onetimesecret-secrets"))'
adr035_items="$adr035_items | $secrets_removed"
# ADR-037: Pocket ID CR keys on existing rows (clusterParams on helm apps,
# waitForCrds, pocketIdClient) are asserted in check-homepage-appset.sh.
current_norm='map(del(.secretsPath) | del(.esoSecretsPath) | del(.esoSourcePath) | del(.clusterParams) | del(.waitForCrds) | del(.pocketIdClient)) | del(.[] | select(.name == "app-atuin") | .createNamespace)'
# ADR-060: six rows moved from an upstream chart repo to a local wrapper chart
# (chartPath); the pins are asserted in check-gha-runners.sh, check-homepage-appset.sh
# and the wrappers' Chart.yaml. Drop the chart source fields on both sides.
adr060_rows='.name == "platform-pocket-id-operator" or .name == "platform-gha-runner-scale-set-controller" or .name == "self-hosted-github-runners" or .name == "platform-cnpg-operator" or .name == "platform-reloader" or .name == "platform-cnpg-cluster-helm"'
current_norm="$current_norm"' | del(.[] | select('"$adr060_rows"') | (.chart, .chartRepo, .chartVersion, .chartPath))'
# Normalise ${against} the same way: once #119 is on master it carries secretsPath too,
# and a one-sided del() turns every secretsPath row into a false "changed" diff.
adr035_items="$adr035_items | $current_norm"
echo "$master_prod" | yq -o=json "$adr035_items" >"$tmpdir/master-prod.json"
echo "$prod_items" | yq -o=json "$current_norm" >"$tmpdir/prod.json"
cat >"$tmpdir/prod-allowed.json" <<'EOF'
["app-onetimesecret-database", "app-vaultwarden-database", "app-onetimesecret-secrets", "app-onetimesecret", "app-vaultwarden", "app-forgejo-database", "app-forgejo", "app-litellm-database", "app-litellm", "platform-sops-secrets-operator", "platform-gha-runner-scale-set-controller", "self-hosted-github-runners", "platform-cloudflare-operator", "platform-cloudflare-public-edge", "platform-pocket-id-operator", "platform-pocket-id-clients", "platform-pod-resource-policy"]
EOF
yq -n -o=json '
  (load("'"$tmpdir/prod.json"'") | map(.name)) - (load("'"$tmpdir/master-prod.json"'") | map(.name))
' >"$tmpdir/prod-extras.json"
if [[ "$(yq -n 'load("'"$tmpdir/prod-extras.json"'") - load("'"$tmpdir/prod-allowed.json"'") | length')" -ne 0 ]]; then
  echo "prod extras vs ${against} must be a subset of $(cat "$tmpdir/prod-allowed.json"); got: $(cat "$tmpdir/prod-extras.json")" >&2
  exit 1
fi
prod_missing=$(yq -n -o=json '
  (load("'"$tmpdir/master-prod.json"'") | map(.name)) - (load("'"$tmpdir/prod.json"'") | map(.name))
')
if [[ "$(echo "$prod_missing" | yq 'length')" -ne 0 ]]; then
  echo "prod dropped apps vs ${against}: $prod_missing" >&2
  exit 1
fi
if ! diff -u \
  <(yq -P 'map(select(.name != "app-onetimesecret-database" and .name != "app-vaultwarden-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "app-vaultwarden" and .name != "app-forgejo-database" and .name != "app-forgejo" and .name != "app-litellm-database" and .name != "app-litellm" and .name != "platform-sops-secrets-operator" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners" and .name != "platform-cloudflare-operator" and .name != "platform-cloudflare-public-edge" and .name != "platform-pocket-id-operator" and .name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by(.name) | map(sort_keys(.))' "$tmpdir/master-prod.json") \
  <(yq -P 'map(select(.name != "app-onetimesecret-database" and .name != "app-vaultwarden-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "app-vaultwarden" and .name != "app-forgejo-database" and .name != "app-forgejo" and .name != "app-litellm-database" and .name != "app-litellm" and .name != "platform-sops-secrets-operator" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners" and .name != "platform-cloudflare-operator" and .name != "platform-cloudflare-public-edge" and .name != "platform-pocket-id-operator" and .name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by(.name) | map(sort_keys(.))' "$tmpdir/prod.json"); then
  echo "prod changed existing app fields vs ${against}" >&2
  exit 1
fi

# k3d may add app-verdaccio (ADR-026) and ARC apps (ADR-027) vs master.
echo "$before" | yq -o=json "$adr035_items" >"$tmpdir/before.json"
echo "$k3d_items" | yq -o=json "$current_norm" >"$tmpdir/k3d.json"
cat >"$tmpdir/allowed.json" <<'EOF'
["app-verdaccio", "app-onetimesecret-database", "app-vaultwarden-database", "app-onetimesecret-secrets", "app-onetimesecret", "app-vaultwarden", "app-jellyfin", "app-plex", "app-forgejo-database", "app-forgejo", "app-litellm-database", "app-litellm", "app-playwright-mcp", "platform-sops-secrets-operator", "platform-gha-runner-scale-set-controller", "self-hosted-github-runners", "platform-cloudflare-operator", "platform-cloudflare-public-edge", "platform-pocket-id-operator", "platform-pocket-id-clients", "platform-pod-resource-policy"]
EOF
yq -n -o=json '
  (load("'"$tmpdir/k3d.json"'") | map(.name)) - (load("'"$tmpdir/before.json"'") | map(.name))
' >"$tmpdir/extras.json"
if [[ "$(yq -n 'load("'"$tmpdir/extras.json"'") - load("'"$tmpdir/allowed.json"'") | length')" -ne 0 ]]; then
  echo "k3d extras vs ${against} must be a subset of $(cat "$tmpdir/allowed.json"); got: $(cat "$tmpdir/extras.json")" >&2
  exit 1
fi
# ADR-052 release N+1: the operator retires on k3d (features.k3d.yaml drops its
# enabled override; secretsBackend=eso made it redundant). Drop it from the
# ${against} side; the field diff below already drops it on both sides.
k3d_removed='map(select(.name != "platform-sops-secrets-operator"))'
missing=$(yq -n -o=json '
  (load("'"$tmpdir/before.json"'") | '"$k3d_removed"' | map(.name)) - (load("'"$tmpdir/k3d.json"'") | map(.name))
')
if [[ "$(echo "$missing" | yq 'length')" -ne 0 ]]; then
  echo "k3d dropped apps vs ${against}: $missing" >&2
  exit 1
fi
# Shared names: k3d minus allowed extras equals master items.
# Overlay valueFiles on an existing app (ADR-026) is allowed; do not treat
# that extra key as a field change vs ${against}.
# Drop the allowed extras on BOTH sides: once an extra exists on ${against}
# (as onetimesecret, verdaccio, the runners and cloudflare now do), filtering
# only k3d reports a false diff. Same reasoning as the prod comparison above.
if ! diff -u \
  <(yq -P 'map(select(.name != "app-verdaccio" and .name != "app-onetimesecret-database" and .name != "app-vaultwarden-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "app-vaultwarden" and .name != "app-jellyfin" and .name != "app-plex" and .name != "app-forgejo-database" and .name != "app-forgejo" and .name != "app-litellm-database" and .name != "app-litellm" and .name != "app-playwright-mcp" and .name != "platform-sops-secrets-operator" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners" and .name != "platform-cloudflare-operator" and .name != "platform-cloudflare-public-edge" and .name != "platform-pocket-id-operator" and .name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by(.name) | map(del(.valueFiles) | sort_keys(.))' "$tmpdir/before.json") \
  <(yq -P 'map(select(.name != "app-verdaccio" and .name != "app-onetimesecret-database" and .name != "app-vaultwarden-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "app-vaultwarden" and .name != "app-jellyfin" and .name != "app-plex" and .name != "app-forgejo-database" and .name != "app-forgejo" and .name != "app-litellm-database" and .name != "app-litellm" and .name != "app-playwright-mcp" and .name != "platform-sops-secrets-operator" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners" and .name != "platform-cloudflare-operator" and .name != "platform-cloudflare-public-edge" and .name != "platform-pocket-id-operator" and .name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by(.name) | map(del(.valueFiles) | sort_keys(.))' "$tmpdir/k3d.json"); then
  echo "k3d changed existing app fields vs ${against}" >&2
  exit 1
fi

# Equal except generators. Harmless no-ops if ignoreApplicationDifferences /
# former gha-runner helm.parameters / PruneLast blocks are already absent.
without_generators() {
  yq -o=json 'del(.spec.generators) | del(.spec.ignoreApplicationDifferences)' \
    | python3 -c '
import json, re, sys
doc = json.load(sys.stdin)
tp = doc.get("spec", {}).get("templatePatch") or ""
# ADR-040: directory (local chart) apps can also take the overlay as a
# multi-source app (checked by check-homepage-appset.sh). Fold that block back
# to the master single-source form first: drop the multi-source branch and its
# extra {{- end }}, and restore the master clusterParams condition.
tp = re.sub(
    r"\n[ \t]*\{\{- if \$overlay \}\}\n[ \t]*sources:\n[ \t]*- repoURL: \{\{ \$srcRepo.*?ref: overlay\n[ \t]*\{\{- else \}\}",
    "",
    tp,
    count=1,
    flags=re.S,
)
tp = re.sub(
    r"(\n {4}\{\{- end \}\})\n {2}\{\{- end \}\}(\n {2}\{\{- end \}\}\n[ \t]*\{\{- if eq \.autoSync)",
    r"\1\2",
    tp,
    count=1,
)
tp = re.sub(r"\n[ \t]*\{\{- \$clusterParams := [^\n]*\}\}", "", tp, count=1)
tp = tp.replace(
    "{{- if $clusterParams }}",
    "{{- if and (hasKey . \"clusterParams\") (eq .clusterParams \"true\") }}",
)
# ADR-040 consumer hook: listed helm apps get an overlay value file and a
# third `ref: overlay` source (checked by check-homepage-appset.sh); strip the
# $overlay flag and both guarded blocks so the zero-diff proof still holds.
tp = re.sub(r"\n[ \t]*\{\{- \$overlay := [^\n]*\}\}", "", tp, count=1)
tp = re.sub(r"\n[ \t]*\{\{- if \$overlay \}\}.*?\{\{- end \}\}", "", tp, count=2, flags=re.S)
# ADR-034 phase 2: the code repo URL/revision are generator values now; map the
# expressions back to the master literals so the zero-diff proof still holds.
tp = tp.replace("{{ .values.codeRepoUrl | toJson }}", "https://example.invalid/code.git")
tp = tp.replace("{{ .values.codeRevision | toJson }}", "HEAD")
# ADR-034 consumer hooks: per-app sourceRepoUrl/sourceRevision overrides
# (argocd_app_source_overrides) pick the directory source; drop the override
# block and map the chosen values back to the master literals.
tp = re.sub(
    r"\n[ \t]*\{\{- \$srcRepo := \.values\.codeRepoUrl \}\}.*?\{\{- \$srcRev = \.sourceRevision \}\}\n[ \t]*\{\{- end \}\}",
    "",
    tp,
    count=1,
    flags=re.S,
)
tp = tp.replace("{{ $srcRepo | toJson }}", "https://example.invalid/code.git")
tp = tp.replace("{{ $srcRev | toJson }}", "HEAD")
# ADR-026 optional overlay valueFiles range (if + range, two ends). Master has
# only the base valueFile line, so strip the range from both sides.
tp = re.sub(
    r"\n[ \t]*\{\{- if and \(hasKey \. \"valueFiles\"\) \.valueFiles \}\}"
    r"\s*\{\{- range \.valueFiles \}\}.*?\{\{- end \}\}\s*\{\{- end \}\}(?=\n)",
    "",
    tp,
    count=1,
    flags=re.S,
)
tp = re.sub(
    r"\n[ \t]*\{\{- if eq \.chart \"gha-runner-scale-set\" \}\}.*?\{\{- end \}}\n",
    "\n",
    tp,
    count=1,
    flags=re.S,
)
tp = re.sub(
    r"\n[ \t]*\{\{- if eq \.name \"self-hosted-github-runners\" \}\}.*?\{\{- end \}}\n",
    "\n",
    tp,
    count=1,
    flags=re.S,
)
# ADR-060: a helm row with chartPath renders a local wrapper chart from the code
# repo (checked by check-homepage-appset.sh); drop that branch and its extra end.
tp = re.sub(
    r"\n[ \t]*\{\{- if and \(hasKey \. \"chartPath\"\) \.chartPath \}\}.*?\{\{- else \}\}",
    "",
    tp,
    count=1,
    flags=re.S,
)
tp = re.sub(
    r"(targetRevision: \{\{ \.chartVersion \| toJson \}\}\n[ \t]*\{\{- end \}\})\n[ \t]*\{\{- end \}\}",
    r"\1",
    tp,
    count=1,
)
# ADR-035: the app-template valuesObject block (homepage-only on master,
# global cluster parameters + homepage now) is checked by
# check-homepage-appset.sh; strip it from both sides.
tp = re.sub(
    r"\n[ \t]*\{\{- if (?:and \(eq \.chart \"app-template\"\) \(hasKey \. \"homepage\"\)|eq \.chart \"app-template\") \}\}\n"
    r".*?(?=\n[ \t]*- repoURL: https://[^\n]+\.git\n[ \t]*targetRevision: HEAD\n[ \t]*ref: values)",
    "",
    tp,
    count=1,
    flags=re.S,
)
# ADR-036: the directory-source clusterParams block (local-chart apps get the
# ApplicationSet values as helm valuesObject.global) is checked by
# check-homepage-appset.sh; strip it from both sides.
tp = re.sub(
    r"\n[ \t]*\{\{- if and \(hasKey \. \"clusterParams\"\) \(eq \.clusterParams \"true\"\) \}\}\n.*?\n[ \t]*\{\{- end \}\}",
    "",
    tp,
    count=1,
    flags=re.S,
)
# #119: optional secretsPath third source (checked by check-homepage-appset.sh).
tp = re.sub(
    r"\n[ \t]*\{\{- if and \(hasKey \. \"secretsPath\"\) \.secretsPath \}\}.*?\{\{- end \}\}(?=\n)",
    "",
    tp,
    count=1,
    flags=re.S,
)
# ADR-052: secretsBackend / cutover hooks; strip so the zero-diff proof holds.
tp = re.sub(
    r"\n[ \t]*\{\{- \$eso := .*?\n[ \t]*\{\{- \$cutover := [^\n]*\}\}",
    "",
    tp,
    count=1,
    flags=re.S,
)
tp = tp.replace("{{ $srcPath | toJson }}", "{{ .sourcePath | toJson }}")
tp = re.sub(
    r"\n[ \t]*\{\{- if \$secretsPath \}\}.*?\{\{- end \}\}(?=\n)",
    "",
    tp,
    count=1,
    flags=re.S,
)
tp = re.sub(
    r"\n[ \t]*\{\{- if \$cutover \}\}.*?\{\{- end \}\}(?=\n)",
    "",
    tp,
    count=1,
    flags=re.S,
)
# ADR-037: waitForCrds adds SkipDryRunOnMissingResource and a sync retry to rows
# whose CRDs come from another row; strip it so the zero-diff proof holds.
tp = re.sub(r"\n[ \t]*\{\{- \$waitForCrds := [^\n]*\}\}", "", tp, count=1)
tp = re.sub(r"\n[ \t]*\{\{- if \$waitForCrds \}\}.*?\{\{- end \}\}(?=\n)", "", tp, flags=re.S)
if "spec" in doc:
    doc["spec"]["templatePatch"] = tp
# ADR-034 phase 2: annotation keys lost the owner prefix; map back to master.
out = json.dumps(doc).replace("homelab/gitops-toggle", "example.invalid/gitops-toggle").replace("homelab/source-kind", "example.invalid/source-kind")
sys.stdout.write(out)
' | yq -P 'sort_keys(..)'
}

if ! diff -u \
  <(without_generators <"$tmpdir/master-appset.yaml") \
  <(echo "$prod_build" | without_generators); then
  echo "kustomize build argocd/bootstrap vs ${against} applicationset.yaml must be equal except .spec.generators" >&2
  exit 1
fi

# templatePatch renderer vs origin/master, independently: master prod
# effective set + master templatePatch vs current prod items + current
# templatePatch. This is not Argo templatePatch apply (no {{ }} in
# .spec.template). Live Application equality is k3d rows 16-17 / owner 44-45.
yq -r '.spec.templatePatch' "$tmpdir/master-appset.yaml" >"$tmpdir/before.patch"
echo "$prod_build" | yq -r '.spec.templatePatch' >"$tmpdir/after.patch"

render_patches() {
  local items_json="$1" patch="$2" out="$3"
  local i name len dir
  dir="$tmpdir/render-$(basename "$out")"
  mkdir -p "$dir"
  len=$(echo "$items_json" | yq 'length')
  if [[ "$len" -eq 0 ]]; then
    echo '[]' >"$out"
    return
  fi
  i=0
  while [[ $i -lt $len ]]; do
    # Base git generator values (ADR-035); empty as in Git.
    echo "$items_json" | yq -P ".[$i] | .values = (.values // {\"baseDomain\": \"\", \"tsSuffix\": \"\", \"cloudflarePublicEnabled\": \"false\", \"publicDomain\": \"\", \"atuinPublicSubdomain\": \"\", \"cloudflareAccountId\": \"\", \"pocketIdClients\": \"\", \"pocketIdStoreClientSecret\": \"true\", \"codeRepoUrl\": \"https://example.invalid/code.git\", \"codeRevision\": \"HEAD\", \"overlayRepoUrl\": \"\", \"overlayRevision\": \"HEAD\", \"overlayPath\": \"overlay\", \"secretsBackend\": \"sops\", \"esoSopsCutover\": \"false\"})" >"$tmpdir/item.yaml"
    name=$(yq -r '.name' "$tmpdir/item.yaml")
    (cd "$render_pkg" && go run . "$patch" "$tmpdir/item.yaml") >"$tmpdir/patch.out.yaml"
    NAME="$name" PATCH="$tmpdir/patch.out.yaml" yq -n -o=json '
      {"name": strenv(NAME), "patch": load(strenv(PATCH))}
    ' >"$dir/${name}.json"
    i=$((i + 1))
  done
  # ADR-035: global cluster parameters and the derived Homepage href are
  # asserted in check-homepage-appset.sh; drop them so the rest must match.
  yq ea -o=json '[.]' "$dir"/*.json | yq -P '
    map(
      del(.patch.spec.sources[2])
      # ADR-037 waitForCrds (asserted in check-homepage-appset.sh)
      | del(.patch.spec.syncPolicy.retry)
      | with(select(.patch.spec.syncPolicy.syncOptions != null); .patch.spec.syncPolicy.syncOptions |= map(select(. != "SkipDryRunOnMissingResource=true")))
      | with(select(.name == "app-atuin"); .patch.spec.syncPolicy.syncOptions |= map(select(. == "CreateNamespace=false") = "CreateNamespace=true"))
      | del(.patch.spec.sources[0].helm.valuesObject.global)
      | del(.patch.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/href"])
      | with(select((.patch.spec.sources[0].helm.valuesObject // {"x": 1} | length) == 0); del(.patch.spec.sources[0].helm.valuesObject))
      # ADR-060 wrapper rows: the chart source moved (asserted in check-homepage-appset.sh)
      | with(select('"$adr060_rows"'); del(.patch.spec.sources[0].chart, .patch.spec.sources[0].repoURL, .patch.spec.sources[0].targetRevision, .patch.spec.sources[0].path))
    ) | sort_by(.name) | map(sort_keys(..))' >"$out"
}

render_patches "$(echo "$master_prod" | yq -o=json "$secrets_removed")" "$tmpdir/before.patch" "$tmpdir/apps.before.yaml"
render_patches "$prod_items" "$tmpdir/after.patch" "$tmpdir/apps.after.yaml"
# Prod may add ARC apps vs ${against}; shared apps must still render identically.
if ! diff -u \
  <(yq -P 'map(select(.name != "app-onetimesecret-database" and .name != "app-vaultwarden-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "app-vaultwarden" and .name != "app-forgejo-database" and .name != "app-forgejo" and .name != "app-litellm-database" and .name != "app-litellm" and .name != "platform-sops-secrets-operator" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners" and .name != "platform-cloudflare-operator" and .name != "platform-cloudflare-public-edge" and .name != "platform-pocket-id-operator" and .name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by(.name) | map(sort_keys(..))' "$tmpdir/apps.before.yaml") \
  <(yq -P 'map(select(.name != "app-onetimesecret-database" and .name != "app-vaultwarden-database" and .name != "app-onetimesecret-secrets" and .name != "app-onetimesecret" and .name != "app-vaultwarden" and .name != "app-forgejo-database" and .name != "app-forgejo" and .name != "app-litellm-database" and .name != "app-litellm" and .name != "platform-sops-secrets-operator" and .name != "platform-gha-runner-scale-set-controller" and .name != "self-hosted-github-runners" and .name != "platform-cloudflare-operator" and .name != "platform-cloudflare-public-edge" and .name != "platform-pocket-id-operator" and .name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by(.name) | map(sort_keys(..))' "$tmpdir/apps.after.yaml"); then
  echo "templatePatch renderer output for shared apps differs vs ${against}" >&2
  exit 1
fi
yq -e '.[] | select(.name == "platform-gha-runner-scale-set-controller")' "$tmpdir/apps.after.yaml" >/dev/null || {
  echo "templatePatch renderer must emit platform-gha-runner-scale-set-controller on prod" >&2
  exit 1
}
yq -e '.[] | select(.name == "self-hosted-github-runners")' "$tmpdir/apps.after.yaml" >/dev/null || {
  echo "templatePatch renderer must emit self-hosted-github-runners on prod" >&2
  exit 1
}

echo "ok"
