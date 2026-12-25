#!/usr/bin/env bash
# ADR-037: every Pocket ID client CR renders with its pinned id, group, Secret and
# Prune=false,Delete=false, wherever it lives (an app's own values, the
# pocket-id-clients chart, or the litellm wrapper chart), and the adoption
# switch reaches each one. Hermes' CRs live in the roster ApplicationSet
# (check-homepage-appset.sh renders that templatePatch and asserts them).
# Renders the pinned upstream charts (helm pull, network), no cluster.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
fail() { echo "check-pocket-id-clients: $*" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

row() { yq -r ".[] | select(.name == \"$1\") | .$2" argocd/config/features.yaml; }
pull() { # <row name>: chart dir for that features.yaml row
  local repo chart ver
  repo=$(row "$1" chartRepo); chart=$(row "$1" chart); ver=$(row "$1" chartVersion)
  [[ -d $tmp/$chart ]] && { echo "$tmp/$chart"; return; }
  if [[ $repo == http* ]]; then helm pull "$chart" --repo "$repo" --version "$ver" --untar --untardir "$tmp" >/dev/null 2>&1
  else helm pull "oci://$repo/$chart" --version "$ver" --untar --untardir "$tmp" >/dev/null 2>&1; fi
  echo "$tmp/$chart"
}
# render <row> <namespace> <store> [extra value files...]
render() {
  local name=$1 ns=$2 store=$3; shift 3
  local dir; dir=$(pull "$name")
  local files=(-f "$(row "$name" valuesPath)/$(row "$name" valueFile)")
  for f in "$@"; do files+=(-f "$(row "$name" valuesPath)/$f"); done
  local adopt=()
  [[ $store == false && $(row "$name" pocketIdClient) == true ]] && adopt=(--set rawResources.pocket-id-client.spec.spec.secret.storeClientSecret=false)
  helm template "$name" "$dir" -n "$ns" "${files[@]}" --set global.baseDomain=example.test \
    --set global.tsSuffix=-w1 --set-string "global.pocketIdStoreClientSecret=$store" "${adopt[@]}" |
    yq 'select(.apiVersion == "pocketid.internal/v1alpha1")'
}
# expect <yaml> <client id> <group> <secret or -> <public> [clientID key] [clientSecret key]
expect() {
  local y=$1 id=$2 grp=$3 sec=$4 pub=$5 kid=${6:-} ksec=${7:-}
  c=$(yq "select(.kind == \"PocketIDOIDCClient\" and .metadata.name == \"$id\")" <<<"$y")
  [[ -n $c ]] || fail "no client CR $id"
  yq -e "select(.kind == \"PocketIDUserGroup\" and .metadata.name == \"$grp\") | .spec.name == \"$grp\"" <<<"$y" >/dev/null || fail "$id: no group CR $grp"
  yq -e ".spec.clientID == \"$id\" and .spec.isPublic == $pub and (.spec.allowedUserGroups[0].name == \"$grp\")" <<<"$c" >/dev/null || fail "$id: id, type or group"
  yq -e '.spec.callbackUrls | length > 0' <<<"$c" >/dev/null || fail "$id: no callback URL"
  [[ $(yq -N '.metadata.annotations["argocd.argoproj.io/sync-options"]' <<<"$y" | sort -u) == "Prune=false,Delete=false" ]] || fail "$id: every CR needs Prune=false,Delete=false"
  if [[ $sec == - ]]; then
    yq -e '.spec.secret.enabled == false' <<<"$c" >/dev/null || fail "$id: public client must have no Secret"
  else
    yq -e ".spec.secret.name == \"$sec\"" <<<"$c" >/dev/null || fail "$id: Secret name"
    [[ -z $kid ]] || yq -e ".spec.secret.keys.clientID == \"$kid\" and .spec.secret.keys.clientSecret == \"$ksec\"" <<<"$c" >/dev/null || fail "$id: Secret keys"
  fi
}
store_of() { yq "select(.kind == \"PocketIDOIDCClient\" and .metadata.name == \"$2\") | .spec.secret.storeClientSecret" <<<"$1"; }

for store in true false; do
  want=$([[ $store == true ]] && echo "true|null" || echo "false")
  ots=$(render app-onetimesecret platform-apps $store);   expect "$ots" onetimesecret onetimesecret-users onetimesecret-oidc false
  vw=$(render app-vaultwarden vaultwarden $store);        expect "$vw" vaultwarden vaultwarden-users vaultwarden-oidc false
  jf=$(render app-jellyfin jellyfin $store values-k3d.yaml); expect "$jf" jellyfin jellyfin-users jellyfin-oidc false
  t3=$(render app-t3-relay t3-relay $store);              expect "$t3" t3-code t3-relay-users - true
  coder=$(render platform-coder coder $store);            expect "$coder" coder coder-users coder-oidc false
  bs=$(render app-backstage platform-apps $store);        expect "$bs" backstage backstage-users backstage-oidc false
  fj=$(render app-forgejo platform-apps $store);          expect "$fj" forgejo forgejo-users forgejo-oidc false key secret
  # Helm replaces lists across value files: the backup layer must keep the CRs
  fjb=$(render app-forgejo platform-apps $store values-k3d.yaml values-backup.yaml); expect "$fjb" forgejo forgejo-users forgejo-oidc false key secret
  for pair in ots:onetimesecret vw:vaultwarden jf:jellyfin coder:coder bs:backstage fj:forgejo fjb:forgejo; do
    var=${pair%%:*} id=${pair##*:}
    got=$(store_of "${!var}" "$id")
    [[ $got =~ ^($want)$ ]] || fail "$id: storeClientSecret is $got with pocketIdStoreClientSecret=$store"
  done

  chart=helm/charts/pocket-id-clients
  mapfile -t keys < <(yq -r '.clients | keys | .[]' "$chart/values.yaml")
  list=$(IFS=,; echo "${keys[*]}")
  central=$(helm template pic "$chart" --set global.baseDomain=example.test --set-string "global.pocketIdStoreClientSecret=$store" --set "global.pocketIdClients=${list//,/\\,}")
  [[ $(grep -c '^kind: PocketIDInstance$' <<<"$central") -eq 1 ]] || fail "expected one PocketIDInstance"
  expect "$central" argocd argocd-admins argocd-oidc false
  expect "$central" homepage homepage-users homepage-oidc false
  yq -e 'select(.metadata.name == "argocd" and .kind == "PocketIDOIDCClient") | .spec.secret.additionalLabels["app.kubernetes.io/part-of"] == "argocd"' <<<"$central" >/dev/null || fail "argocd-oidc must carry part-of: argocd"
  [[ $(store_of "$central" homepage) == "$store" ]] || fail "central chart storeClientSecret"

  # LiteLLM: the wrapper chart helm/charts/litellm templates the CRs itself;
  # the app's values turn pocketId on and the vendored child renders from
  # `litellm:`. Callback URL is built from the cluster parameters.
  lw=$(helm template app-litellm helm/charts/litellm -n platform-apps \
    -f argocd/apps/litellm/values.yaml --set global.baseDomain=example.test \
    --set global.tsSuffix=-w1 --set-string "global.pocketIdStoreClientSecret=$store" 2>/dev/null |
    yq 'select(.apiVersion == "pocketid.internal/v1alpha1")')
  expect "$lw" litellm litellm-admins litellm-oidc false
  yq -e 'select(.kind == "PocketIDOIDCClient" and .metadata.name == "litellm") | .spec.callbackUrls[0] == "https://litellm-w1.example.test/sso/callback"' <<<"$lw" >/dev/null || fail "litellm: callback URL from cluster params"
  [[ $(store_of "$lw" litellm) == "$store" ]] || fail "litellm wrapper storeClientSecret"
done

chart=helm/charts/pocket-id-clients
[[ -z $(helm template pic "$chart") ]] || fail "pocket-id-clients defaults must render nothing"
helm template pic "$chart" --set global.baseDomain=example.test --set global.pocketIdClients=nope >/dev/null 2>&1 && fail "unknown client must fail"
# Terraform's list (terraform/argocd.tf, local.pocketid_clients) names exactly the chart's clients
mapfile -t tf < <(awk '/pocketid_clients = /{f=1} f{print} f&&/ : \[\]/{exit}' terraform/argocd.tf | grep -oE '"[a-z0-9-]+"' | tr -d '"' | sort -u)
[[ "$(printf '%s\n' "${tf[@]}")" == "$(yq -r '.clients | keys | .[]' "$chart/values.yaml" | sort)" ]] || fail "terraform/argocd.tf pocketid_clients must equal the chart's clients"
echo "check-pocket-id-clients: ok"
