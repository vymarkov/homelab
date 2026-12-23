#!/usr/bin/env bash
# ADR-037: the clients chart renders every client, and Terraform only names clients the chart has.
# Offline: helm template + yq, no cluster.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
fail() { echo "check-pocket-id-clients: $*" >&2; exit 1; }

chart=helm/charts/pocket-id-clients
mapfile -t keys < <(yq -r '.clients | keys | .[]' "$chart/values.yaml")
list=$(IFS=,; echo "${keys[*]}")
out=$(helm template pic "$chart" --set global.baseDomain=example.test --set global.tsSuffix=-w1 --set "global.pocketIdClients=${list//,/\\,}")

n=${#keys[@]}
[[ $(grep -c '^kind: PocketIDOIDCClient$' <<<"$out") -eq $n ]] || fail "expected $n PocketIDOIDCClient"
[[ $(grep -c '^kind: PocketIDUserGroup$' <<<"$out") -eq $n ]] || fail "expected $n PocketIDUserGroup"
[[ $(grep -c '^kind: PocketIDInstance$' <<<"$out") -eq 1 ]] || fail "expected one PocketIDInstance"
[[ -z $(helm template pic "$chart") ]] || fail "defaults must render nothing"

clients=$(yq 'select(.kind == "PocketIDOIDCClient")' <<<"$out")
for k in "${keys[@]}"; do
  yq -e "select(.metadata.name == \"$k\") | .spec.clientID == \"$k\"" <<<"$clients" >/dev/null || fail "client $k: clientID must be pinned to its key"
done
# every CR keeps Argo CD from deleting a Pocket ID object when it leaves Git
[[ $(yq 'select(.kind != null) | .metadata.annotations["argocd.argoproj.io/sync-options"]' <<<"$out" | grep -c '^Prune=false,Delete=false$') -eq $((2 * n + 1)) ]] || fail "every CR needs Prune=false,Delete=false"
# Secret names and keys the consumers read (ADR-037 table)
yq -e 'select(.metadata.name == "forgejo") | (.spec.secret.name == "forgejo-oidc") and (.spec.secret.keys.clientID == "key") and (.spec.secret.keys.clientSecret == "secret")' <<<"$clients" >/dev/null || fail "forgejo Secret keys"
yq -e 'select(.metadata.name == "argocd") | .spec.secret.additionalLabels["app.kubernetes.io/part-of"] == "argocd"' <<<"$clients" >/dev/null || fail "argocd-oidc must carry part-of: argocd"
for k in hermes t3-code; do
  yq -e "select(.metadata.name == \"$k\") | (.spec.isPublic == true) and (.spec.secret.enabled == false)" <<<"$clients" >/dev/null || fail "$k must be public with no Secret"
done
# a name the chart does not know must fail loudly, not render half a cluster
helm template pic "$chart" --set global.baseDomain=example.test --set global.pocketIdClients=nope >/dev/null 2>&1 && fail "unknown client must fail"

# Terraform's list (terraform/argocd.tf, local.pocketid_clients) only names chart keys
mapfile -t tf < <(sed -n '/pocketid_clients = /,/\]) : \[\]/p' terraform/argocd.tf | grep -oE '"[a-z0-9-]+"' | tr -d '"' | grep -vx '' | sort -u)
for t in "${tf[@]}"; do
  printf '%s\n' "${keys[@]}" | grep -qx "$t" || fail "terraform/argocd.tf names client '$t' that the chart does not have"
done
[[ ${#tf[@]} -ge $n ]] || fail "terraform/argocd.tf lists ${#tf[@]} clients, the chart has $n"
echo "check-pocket-id-clients: ok"
