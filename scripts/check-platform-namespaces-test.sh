#!/usr/bin/env bash
# Self-test for check-platform-namespaces.sh (ADR-019): builds a small fixture
# repo in a temp dir and checks that the guard passes it and fails each
# mutation. Offline; needs yq v4. Prints "ok".
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
guard="$here/check-platform-namespaces.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fixture() {
  local d=$1
  mkdir -p "$d/terraform" "$d/argocd/config" "$d/argocd/apps/demo/secrets"
  cp "$here/../terraform/namespaces.tf" "$d/terraform/"
  cat >"$d/terraform/network-policies.tf" <<'TF'
resource "kubernetes_network_policy_v1" "platform_apps_default_deny_ingress" {
  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }
}
TF
  cat >"$d/terraform/demo.tf" <<'TF'
resource "kubernetes_config_map_v1" "demo_public" {
  metadata {
    name      = "demo-public"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }
}
TF
  cat >"$d/argocd/config/features.yaml" <<'YAML'
- name: app-demo-secrets
  sourceKind: directory
  sourcePath: argocd/apps/demo/secrets
  namespace: platform-apps
  createNamespace: "false"
- name: app-demo
  sourceKind: helm
  valuesPath: argocd/apps/demo
  valueFile: values.yaml
  namespace: platform-apps
  createNamespace: "false"
YAML
  cat >"$d/argocd/apps/demo/values.yaml" <<'YAML'
fullnameOverride: demo
serviceAccount: {create: true, name: demo, automountServiceAccountToken: false}
extraEnvVarsCM: [demo-public]
env:
  - name: TOKEN
    valueFrom: {secretKeyRef: {name: demo-env, key: TOKEN}}
YAML
  cat >"$d/argocd/apps/demo/secrets/sopssecret-demo.enc.yaml" <<'YAML'
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata: {name: demo}
spec:
  secretTemplates:
    - name: demo-env
YAML
}

n=0
check() { # check <ok|fail> <description> <mutation run inside the fixture dir>
  local want=$1 desc=$2 d="$tmp/$((n += 1))" got
  fixture "$d"
  (cd "$d" && eval "$3")
  if "$guard" "$d" >/dev/null 2>&1; then got=ok; else got=fail; fi
  [[ "$got" == "$want" ]] || { echo "FAIL: $desc: want $want, got $got" >&2; "$guard" "$d" || true; exit 1; }
}

v=argocd/apps/demo/values.yaml
check ok   "baseline fixture" ':'
check fail "createNamespace missing" 'yq -i "del(.[1].createNamespace)" argocd/config/features.yaml'
check fail "createNamespace true" 'yq -i ".[1].createNamespace = \"true\"" argocd/config/features.yaml'
check fail "manifest pinned to another namespace" 'yq -i ".metadata.namespace = \"demo\"" argocd/apps/demo/secrets/sopssecret-demo.enc.yaml'
check ok   "manifest pinned to its own namespace" 'yq -i ".metadata.namespace = \"platform-apps\"" argocd/apps/demo/secrets/sopssecret-demo.enc.yaml'
check fail "second app key reuses a name" 'yq -i ". += [{\"name\": \"app-other\", \"sourceKind\": \"directory\", \"sourcePath\": \"argocd/apps/demo/secrets\", \"namespace\": \"platform-apps\", \"createNamespace\": \"false\"}]" argocd/config/features.yaml'
check fail "app key prefixed by another key" 'yq -i ".[1].name = \"app-demo-extra\" | . += [{\"name\": \"app-demo\", \"sourceKind\": \"helm\", \"valuesPath\": \"argocd/apps/demo\", \"valueFile\": \"values.yaml\", \"namespace\": \"platform-apps\", \"createNamespace\": \"false\"}]" argocd/config/features.yaml'
check fail "secretKeyRef to another app" "yq -i '.env[0].valueFrom.secretKeyRef.name = \"other-env\"' $v"
check fail "envFrom secretRef to another app" "yq -i '.envFrom = [{\"secretRef\": {\"name\": \"other\"}}]' $v"
check fail "secret volume of another app" "yq -i '.volumes = [{\"name\": \"x\", \"secret\": {\"secretName\": \"other-tls\"}}]' $v"
check fail "imagePullSecret of another app" "yq -i '.imagePullSecrets = [{\"name\": \"other-pull\"}]' $v"
check fail "extraEnvVarsSecrets of another app" "yq -i '.extraEnvVarsSecrets = [\"other-env\"]' $v"
check fail "serviceAccount.name unset" "yq -i 'del(.serviceAccount.name)' $v"
check fail "fullnameOverride outside the prefix" "yq -i '.fullnameOverride = \"web\"' $v"
check fail "count on a shared namespace" 'sed -i "/^resource \"kubernetes_namespace_v1\" \"platform_apps\"/a\  count = 1" terraform/namespaces.tf'
check fail "literal namespace outside namespaces.tf" 'sed -i "s/kubernetes_namespace_v1.platform_apps.metadata\[0\].name/\"platform-apps\"/" terraform/demo.tf'
check fail "Terraform object owned by no entry" 'sed -i "s/\"demo-public\"/\"stray\"/" terraform/demo.tf'
check fail "two Terraform resources, same name" 'sed "s/demo_public/demo_public2/" terraform/demo.tf >terraform/demo2.tf'
check fail "nested extraEnvVarsSecrets of another app" "yq -i '.backstage.extraEnvVarsSecrets = [\"other-env\"]' $v"
check fail "nested extraAppConfig of another app" "yq -i '.backstage.extraAppConfig = [{\"filename\": \"a.yaml\", \"configMapRef\": \"other-config\"}]' $v"
check fail "object via local.platform_apps_namespace" 'sed -i "s/kubernetes_namespace_v1.platform_apps.metadata\[0\].name/local.platform_apps_namespace/" terraform/demo.tf'
check fail "directory entry installs a CRD" 'printf "apiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata: {name: demo-things}\n" >argocd/apps/demo/secrets/crd.yaml'
check fail "operator chart in a shared namespace" 'yq -i ".[1].chart = \"demo-operator\"" argocd/config/features.yaml'

echo "ok"
