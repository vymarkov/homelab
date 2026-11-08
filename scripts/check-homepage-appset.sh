#!/usr/bin/env bash
# Renders argocd/bootstrap/applicationset.yaml templatePatch with Go
# text/template + sprig (missingkey=error), same as the ApplicationSet controller.
# Helm is not used here (helm template is for charts only).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
patch=$(yq -r '.spec.templatePatch' "$root/argocd/bootstrap/applicationset.yaml")
render_pkg="$root/scripts/homepage-appset-render"

# CI installs Go with actions/setup-go. Locally: Go 1.24+ on PATH (not via curl).
if ! command -v go >/dev/null 2>&1; then
  echo "go is required on PATH (CI: actions/setup-go; local: install Go from go.mod)" >&2
  exit 1
fi

for field in name group icon description href podSelector; do
  if ! grep -q ".homepage.${field}" <<<"$patch"; then
    echo "templatePatch does not reference .homepage.${field}" >&2
    exit 1
  fi
done

if ! grep -q 'eq .chart "app-template"' <<<"$patch"; then
  echo "templatePatch does not limit valuesObject to app-template" >&2
  exit 1
fi

if ! grep -q 'hasKey . "homepage"' <<<"$patch"; then
  echo "templatePatch does not guard valuesObject with hasKey" >&2
  exit 1
fi

if ! grep -q 'toJson' <<<"$patch"; then
  echo "templatePatch does not pipe homepage values through toJson" >&2
  exit 1
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
printf '%s\n' "$patch" > "$tmpdir/patch.tmpl"

render() {
  local name="$1"
  local item="$2"
  printf '%s\n' "$item" > "$tmpdir/${name}.item.yaml"
  (cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/${name}.item.yaml") > "$tmpdir/${name}.yaml"
}

render plain "$(cat << 'EOF'
name: app-plain
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
EOF
)"

render home "$(cat << 'EOF'
name: app-home
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: app-template
chartVersion: "4.6.2"
valuesPath: argocd/apps/home
valueFile: values.yaml
homepage:
  name: Home
  group: Tools
  icon: home.png
  description: Demo
  href: https://home.example.ts.net
  podSelector: app.kubernetes.io/instance=app-home
EOF
)"

render home-no-block "$(cat << 'EOF'
name: app-home
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: app-template
chartVersion: "4.6.2"
valuesPath: argocd/apps/home
valueFile: values.yaml
EOF
)"

render linkding "$(cat << 'EOF'
name: app-linkding
autoSync: "false"
sourceKind: helm
chartRepo: https://charts.pascaliske.dev
chart: linkding
chartVersion: ""
valuesPath: argocd/apps/linkding
valueFile: values.yaml
homepage:
  name: Linkding
  group: Tools
  icon: linkding.png
  description: Should not render
  href: https://linkding.example.ts.net
  podSelector: app.kubernetes.io/instance=app-linkding
EOF
)"

render directory "$(cat << 'EOF'
name: app-dir
autoSync: "false"
sourceKind: directory
sourcePath: argocd/apps/dir
homepage:
  name: Dir
  group: Tools
  icon: dir.png
  description: Should not render
  href: https://dir.example.ts.net
  podSelector: app.kubernetes.io/instance=app-dir
EOF
)"

yq -e '.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/demo/values.yaml"' "$tmpdir/plain.yaml" >/dev/null
yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/plain.yaml" >/dev/null

cp "$tmpdir/home.yaml" "$tmpdir/home-without.yaml"
yq -i 'del(.spec.sources[0].helm.valuesObject)' "$tmpdir/home-without.yaml"
diff -u "$tmpdir/home-no-block.yaml" "$tmpdir/home-without.yaml"

href=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/href"]' "$tmpdir/home.yaml")
selector=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/pod-selector"]' "$tmpdir/home.yaml")
enabled=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/enabled"]' "$tmpdir/home.yaml")
name=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/name"]' "$tmpdir/home.yaml")
test "$href" = "https://home.example.ts.net"
test "$selector" = "app.kubernetes.io/instance=app-home"
test "$enabled" = "true"
test "$name" = "Home"
yq -e '.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/home/values.yaml"' "$tmpdir/home.yaml" >/dev/null

yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/linkding.yaml" >/dev/null
yq -e '.spec.sources[0].chart == "linkding"' "$tmpdir/linkding.yaml" >/dev/null

if grep -q valuesObject "$tmpdir/directory.yaml"; then
  echo "directory app leaked valuesObject" >&2
  exit 1
fi
yq -e '.spec.source.path == "argocd/apps/dir"' "$tmpdir/directory.yaml" >/dev/null

# Local features.yaml: Atuin carries the ApplicationSet homepage block.
# OneTimeSecret (ADR-028) sets gethomepage annotations in Helm values instead
# so href can follow onetimesecret${ts_suffix} via valueFiles.
names=$(yq -r '.[] | select(has("homepage")) | .name' "$root/argocd/config/features.yaml")
test "$names" = $'app-atuin'
yq -e '.[] | select(.name == "app-onetimesecret") | has("homepage") | not' "$root/argocd/config/features.yaml" >/dev/null
k3d_href=$(yq -r '.ingress.main.annotations["gethomepage.dev/href"]' "$root/argocd/apps/onetimesecret/values-k3d.yaml")
prod_href=$(yq -r '.ingress.main.annotations["gethomepage.dev/href"]' "$root/argocd/apps/onetimesecret/values-prod.yaml")
base_href=$(yq -r '.ingress.main.annotations["gethomepage.dev/href"]' "$root/argocd/apps/onetimesecret/values.yaml")
test "$k3d_href" = "https://onetimesecret-homelab-sandbox-101.tailc64409.ts.net"
test "$prod_href" = "https://onetimesecret.tailc64409.ts.net"
test "$base_href" = "$prod_href"
yq -e '.[] | select(.name == "app-atuin") | .homepage.podSelector == "app.kubernetes.io/instance=app-atuin"' "$root/argocd/config/features.yaml" >/dev/null
atuin_href=$(yq -r '.[] | select(.name == "app-atuin") | .homepage.href' "$root/argocd/config/features.yaml")
[[ "$atuin_href" == https://* ]]
[[ "$atuin_href" == *.ts.net ]]
yq -e '.[] | select(.name == "app-atuin" and .homepage.href != null and .homepage.podSelector != null and .homepage.name != null)' "$root/argocd/config/features.yaml" >/dev/null

yq -e '.[] | select(.name == "app-atuin")' "$root/argocd/config/features.yaml" > "$tmpdir/atuin.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/atuin.item.yaml") > "$tmpdir/atuin.yaml"
yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/enabled"] == "true"' "$tmpdir/atuin.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/pod-selector"] == "app.kubernetes.io/instance=app-atuin"' "$tmpdir/atuin.yaml" >/dev/null
rendered_href=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/href"]' "$tmpdir/atuin.yaml")
test "$rendered_href" = "$atuin_href"

yq -e '.[] | select(.name == "platform-pocket-id")' "$root/argocd/config/features.yaml" > "$tmpdir/pocket.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/pocket.item.yaml") > "$tmpdir/pocket.yaml"
yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/pocket.yaml" >/dev/null

yq -e '.[] | select(.name == "self-hosted-github-runners")' "$root/argocd/config/features.yaml" > "$tmpdir/gha-scaleset.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/gha-scaleset.item.yaml") > "$tmpdir/gha-scaleset.yaml"
yq -e '.spec.syncPolicy.syncOptions[] | select(. == "ServerSideApply=true")' "$tmpdir/gha-scaleset.yaml" >/dev/null
if yq -e '.spec.syncPolicy.syncOptions[] | select(. == "PruneLast=true")' "$tmpdir/gha-scaleset.yaml" >/dev/null 2>&1; then
  echo "PruneLast must not be on self-hosted-github-runners (UNSET patch path removed)" >&2
  exit 1
fi
if yq -e '.spec.syncPolicy.syncOptions[] | select(. == "PruneLast=true")' "$tmpdir/pocket.yaml" >/dev/null 2>&1; then
  echo "PruneLast must not be on platform-pocket-id" >&2
  exit 1
fi

# ADR-015: one ignoreDifferences list on every app (Reloader annotation), plus CNPG extras.
if [[ $(grep -c '^[[:space:]]*ignoreDifferences:' "$root/argocd/bootstrap/applicationset.yaml") -ne 1 ]]; then
  echo "templatePatch must have exactly one ignoreDifferences list" >&2
  exit 1
fi
reloader_ptr='/spec/template/metadata/annotations/reloader.stakater.com~1last-reloaded-from'
for kind in Deployment StatefulSet DaemonSet; do
  yq -e ".spec.ignoreDifferences[] | select(.group == \"apps\" and .kind == \"$kind\") | .jsonPointers[0] == \"$reloader_ptr\"" "$tmpdir/directory.yaml" >/dev/null
  yq -e ".spec.ignoreDifferences[] | select(.group == \"apps\" and .kind == \"$kind\") | .jsonPointers[0] == \"$reloader_ptr\"" "$tmpdir/atuin.yaml" >/dev/null
done
yq -e '.[] | select(.name == "platform-cnpg-cluster-helm")' "$root/argocd/config/features.yaml" > "$tmpdir/cnpg.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/cnpg.item.yaml") > "$tmpdir/cnpg.yaml"
yq -e ".spec.ignoreDifferences[] | select(.kind == \"Deployment\") | .jsonPointers[0] == \"$reloader_ptr\"" "$tmpdir/cnpg.yaml" >/dev/null
yq -e '.spec.ignoreDifferences[] | select(.kind == "Cluster") | .jqPathExpressions[] | select(. == ".spec.affinity")' "$tmpdir/cnpg.yaml" >/dev/null
yq -e '.spec.ignoreDifferences[] | select(.kind == "Cluster") | .jqPathExpressions[] | select(. == ".spec.storage")' "$tmpdir/cnpg.yaml" >/dev/null

yq -e '.[] | select(.name == "platform-reloader") | .chart == "reloader"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "platform-reloader") | .chartVersion == "2.2.18"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "platform-reloader") | .namespace == "reloader"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.reloader.reloadOnCreate == true' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.syncAfterRestart == true' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.reloadStrategy == "annotations"' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.autoReloadAll == false' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.watchGlobally == false' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.ignoreConfigMaps == false' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.namespaces[0] == "homepage"' "$root/argocd/platform/reloader/values.yaml" >/dev/null
yq -e '.reloader.namespaces[1] == "platform-apps"' "$root/argocd/platform/reloader/values.yaml" >/dev/null

echo "ok"
