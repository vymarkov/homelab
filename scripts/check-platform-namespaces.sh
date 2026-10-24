#!/usr/bin/env bash
# ADR-019 guard for the shared platform-apps / platform-system namespaces.
# Offline (yq v4 + grep/awk), no cluster. Prints "ok" or lists every problem.
# Usage: scripts/check-platform-namespaces.sh [repo-root]
#   repo-root defaults to the parent of this script's directory.
#
# Reads only these files, relative to repo-root:
#  - argocd/config/features.yaml: entries whose namespace is platform-apps or
#    platform-system; fields name, namespace, createNamespace, sourceKind,
#    chart, sourcePath, valuesPath, valueFile.
#  - sourceKind helm: <valuesPath>/<valueFile> only (no chart render).
#  - any other sourceKind: every *.yaml / *.yml under <sourcePath>, recursively
#    (*.enc.yaml included; SOPS leaves metadata and secretTemplates names clear).
#  - terraform/namespaces.tf; terraform/**/*.tf (rule 1 literals); top-level
#    terraform/*.tf (resources whose metadata.namespace is
#    kubernetes_namespace_v1.platform_*.metadata[0].name or
#    local.platform_*_namespace).
# References (rule 4) are found by a recursive walk of every map in a file, so
# nested values (backstage.extraEnvVarsSecrets, extraAppConfig) count.
#
# Rules (spec 2026-10-24-shared-platform-namespaces-design.md §4.3):
#  1. kubernetes_namespace_v1.platform_apps / platform_system live only in
#     terraform/namespaces.tf, without count/for_each; the literal names
#     appear nowhere else under terraform/. Terraform objects in a shared
#     namespace reference the resource, not local.platform_*_namespace (the
#     local carries no dependency, so create and destroy order break).
#  2. features.yaml entries in a shared namespace set createNamespace: "false";
#     their directory manifests set no other metadata.namespace.
#  3. Names an app creates are <app> or <app>-*. App key = entry name minus
#     app-/platform- and minus -secrets. Helm entries must set
#     serviceAccount.name. Terraform objects in a shared namespace use a
#     literal name owned by an entry key in that namespace (the only
#     exception is the NetworkPolicy default-deny-ingress).
#  4. References follow the same rule: Secrets, ConfigMaps and ServiceAccounts
#     an app reads or mounts (secretKeyRef, configMapKeyRef, envFrom, volumes,
#     imagePullSecrets, extraEnvVars*, existingSecret, serviceAccountName).
#     RBAC does not stop a pod from mounting any Secret in its namespace.
#  5. No name is used by two app keys in one namespace, or by two Terraform
#     resources of one type; no app key starts with "<other-key>-".
#  6. No operator in a shared namespace (ADR-019 §1): no directory manifest of
#     kind CustomResourceDefinition, no "operator" in the entry name or chart.
#     Heuristic only; a chart such as cloudnative-pg still needs review.
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"

features=argocd/config/features.yaml
ns_tf=terraform/namespaces.tf
fail=0
err() { echo "check-platform-namespaces: $*" >&2; fail=1; }
names=$(mktemp) tfnames=$(mktemp)
trap 'rm -f "$names" "$tfnames"' EXIT

# Every Secret/ConfigMap/ServiceAccount name referenced anywhere in a document.
refs_expr='.. | select(tag == "!!map") | (
  ((.secretKeyRef, .configMapKeyRef, .secretRef, .configMapRef, .configMap) | select(tag == "!!map") | .name),
  ((.configMapRef, .existingSecret, .existingConfigMap, .serviceAccountName) | select(tag == "!!str")),
  (.secret | select(tag == "!!map") | .secretName),
  ((.imagePullSecrets, .extraEnvVarsSecrets, .extraEnvVarsCM) | select(tag == "!!seq") | .[] | ((select(tag == "!!map") | .name), select(tag == "!!str")))
) | select(tag == "!!str")'

# --- rule 1 ---
for r in platform_apps platform_system; do
  grep -q "^resource \"kubernetes_namespace_v1\" \"$r\"" "$ns_tf" 2>/dev/null ||
    err "$ns_tf: missing kubernetes_namespace_v1.$r"
done
if grep -nE '^[[:space:]]*(count|for_each)[[:space:]]*=' "$ns_tf"; then
  err "$ns_tf: shared namespaces take no count/for_each (ADR-019)"
fi
if grep -rnE --include='*.tf' '"platform-(apps|system)"|"kubernetes_namespace_v1" "platform_(apps|system)"' terraform |
  grep -v "^$ns_tf:"; then
  err "outside $ns_tf use kubernetes_namespace_v1.platform_*.metadata[0].name, not a literal or a second namespace resource"
fi

# --- rules 2-4: features.yaml entries in shared namespaces ---
keys=""
while IFS='|' read -r entry ns create kind chart spath vpath vfile; do
  [[ -n "$entry" ]] || continue
  key=${entry#app-}; key=${key#platform-}; key=${key%-secrets}
  keys+="$ns $key"$'\n'
  [[ "$create" == "false" ]] || err "$features: $entry: namespace $ns needs createNamespace: \"false\""
  [[ "$entry $chart" != *operator* ]] ||
    err "$features: $entry: operators go in their own <operator>-system namespace, not $ns (ADR-019 §1)"

  owned=() refs=()
  if [[ "$kind" == helm ]]; then
    f="$vpath/$vfile"
    [[ -f "$f" ]] || { err "$entry: values file $f not found"; continue; }
    [[ -n "$(yq '.serviceAccount.name // ""' "$f")" ]] ||
      err "$f: set serviceAccount.name: $key (no fallback to the default ServiceAccount)"
    mapfile -t owned < <(yq '(.fullnameOverride, .serviceAccount.name) | select(tag == "!!str")' "$f")
    mapfile -t refs < <(yq ea -N "$refs_expr" "$f")
  else
    mapfile -t files < <(find "$spath" -type f \( -name '*.yaml' -o -name '*.yml' \) 2>/dev/null | sort)
    [[ ${#files[@]} -gt 0 ]] || { err "$entry: no manifests under $spath"; continue; }
    mapfile -t owned < <(yq ea -N '(.metadata.name, (select(.kind == "SopsSecret") | .spec.secretTemplates[].name)) | select(tag == "!!str")' "${files[@]}")
    mapfile -t refs < <(yq ea -N "$refs_expr" "${files[@]}")
    while read -r other; do
      [[ -z "$other" ]] || err "$entry: manifest sets metadata.namespace $other; drop it or use $ns"
    done < <(yq ea -N ".metadata.namespace | select(tag == \"!!str\" and . != \"$ns\")" "${files[@]}")
    if [[ -n "$(yq ea -N 'select(.kind == "CustomResourceDefinition") | .metadata.name' "${files[@]}")" ]]; then
      err "$entry: installs a CustomResourceDefinition; operators go in their own <operator>-system namespace (ADR-019 §1)"
    fi
  fi

  for n in "${owned[@]}"; do
    [[ "$n" == "$key" || "$n" == "$key"-* ]] || err "$entry ($ns): name '$n' must be $key or $key-*"
    printf '%s\t%s\t%s\n' "$ns" "$n" "$key" >>"$names"
  done
  for n in "${refs[@]}"; do
    [[ "$n" == "$key" || "$n" == "$key"-* || "$n" == kube-root-ca.crt ]] ||
      err "$entry ($ns): references '$n'; only $key or $key-* (not another app's object)"
  done
done < <(yq -r '.[] | select((.namespace // "") | test("^platform-(apps|system)$")) |
  [.name, .namespace, (.createNamespace // ""), (.sourceKind // ""), (.chart // ""), (.sourcePath // ""), (.valuesPath // ""), (.valueFile // "")] | join("|")' "$features")

keys=$(sort -u <<<"$keys")
while read -r ns a; do
  [[ -n "$a" ]] || continue
  while read -r ns2 b; do
    if [[ "$ns2" == "$ns" && "$b" == "$a"-* ]]; then
      err "$ns: app key '$b' starts with '$a-', so name ownership is ambiguous; rename one"
    fi
  done <<<"$keys"
done <<<"$keys"

# --- rule 3 for Terraform objects in a shared namespace (top-level metadata only) ---
while IFS=$'\t' read -r loc type ns name via; do
  [[ "$via" != local ]] ||
    err "$loc: $type uses local.${ns//-/_}_namespace; use kubernetes_namespace_v1.${ns//-/_}.metadata[0].name (dependency order)"
  if [[ "$name" != \"*\" ]]; then
    err "$loc: $type in $ns needs a literal metadata name (got: $name)"
    continue
  fi
  name=${name//\"/}
  # The namespace-wide deny policy belongs to no app (network-policies.tf).
  if [[ "$type" == kubernetes_network_policy_v1 && "$name" == default-deny-ingress ]]; then
    printf '%s\t%s\t%s\n' "$ns" "$name" "$type" >>"$tfnames"
    continue
  fi
  owner=""
  while read -r kns k; do
    if [[ -n "$k" && "$kns" == "$ns" && ("$name" == "$k" || "$name" == "$k"-*) ]]; then owner=$k; fi
  done <<<"$keys"
  if [[ -z "$owner" ]]; then
    err "$loc: $type '$name' in $ns matches no features.yaml entry key in that namespace"
    continue
  fi
  printf '%s\t%s\t%s\n' "$ns" "$name" "$owner" >>"$names"
  printf '%s\t%s\t%s\n' "$ns" "$name" "$type" >>"$tfnames"
done < <(awk '
  /^resource "/ { inres = 1; meta = 0; nm = ""; ns = ""; type = $2; gsub(/"/, "", type); loc = FILENAME ":" FNR; next }
  inres && !meta && /^[[:space:]]*metadata[[:space:]]*\{/ { meta = 1; next }
  inres && meta && nm == "" && /^[[:space:]]*name[[:space:]]*=/ { v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); nm = v }
  inres && meta && ns == "" && /^[[:space:]]*namespace[[:space:]]*=/ { v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); ns = v }
  inres && /^}/ {
    if (match(ns, /(kubernetes_namespace_v1\.|local\.)platform_(apps|system)/)) {
      n = substr(ns, RSTART, RLENGTH); via = (n ~ /^local/) ? "local" : "resource"
      sub(/^.*platform_/, "platform-", n)
      print loc "\t" type "\t" n "\t" nm "\t" via
    }
    inres = 0
  }' terraform/*.tf)

# --- rule 5 ---
dups=$(sort -u "$names" | awk -F'\t' '{ c[$1 " " $2]++ } END { for (k in c) if (c[k] > 1) print k }')
[[ -z "$dups" ]] || err "name used by two app keys (namespace name): $(tr '\n' ';' <<<"$dups")"
dups=$(awk -F'\t' '{ c[$1 " " $2 " " $3]++ } END { for (k in c) if (c[k] > 1) print k }' "$tfnames")
[[ -z "$dups" ]] || err "two Terraform resources share a name (namespace name type): $(tr '\n' ';' <<<"$dups")"

[[ "$fail" == 0 ]] || exit 1
echo "ok"
