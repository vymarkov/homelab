#!/usr/bin/env bash
# Renders argocd/bootstrap/applicationset.yaml templatePatch with Go
# text/template + sprig (missingkey=error), same as the ApplicationSet controller.
# Helm is not used here (helm template is for charts only).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
patch=$(yq -r '.spec.templatePatch' "$root/argocd/bootstrap/applicationset.yaml")
render_pkg="$root/scripts/homepage-appset-render"

# Go is not pinned in devbox.json; bootstrap a local 1.24.4 toolchain if needed.
ensure_go() {
  if command -v go >/dev/null 2>&1; then
    return
  fi
  local cache="${XDG_CACHE_HOME:-$HOME/.cache}/k8s-homelab-go1.24.4"
  if [[ ! -x "$cache/go/bin/go" ]]; then
    local goarch
    case "$(uname -m)" in
      x86_64) goarch=amd64 ;;
      aarch64|arm64) goarch=arm64 ;;
      *) echo "unsupported arch $(uname -m) for Go bootstrap" >&2; exit 1 ;;
    esac
    mkdir -p "$cache"
    curl -fsSL "https://go.dev/dl/go1.24.4.linux-${goarch}.tar.gz" | tar -C "$cache" -xz
  fi
  PATH="$cache/go/bin:$PATH"
  export PATH
}
ensure_go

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

# Local features.yaml: only Atuin carries the block; render that generator item.
names=$(yq -r '.[] | select(has("homepage")) | .name' "$root/argocd/config/features.yaml")
test "$names" = "app-atuin"
yq -e '.[] | select(.name == "app-atuin") | .homepage.podSelector == "app.kubernetes.io/instance=app-atuin"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "app-atuin") | .homepage.href == "https://atuin.tailc64409.ts.net"' "$root/argocd/config/features.yaml" >/dev/null

yq -e '.[] | select(.name == "app-atuin")' "$root/argocd/config/features.yaml" > "$tmpdir/atuin.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/atuin.item.yaml") > "$tmpdir/atuin.yaml"
yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/enabled"] == "true"' "$tmpdir/atuin.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/pod-selector"] == "app.kubernetes.io/instance=app-atuin"' "$tmpdir/atuin.yaml" >/dev/null

yq -e '.[] | select(.name == "platform-pocket-id")' "$root/argocd/config/features.yaml" > "$tmpdir/pocket.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/pocket.item.yaml") > "$tmpdir/pocket.yaml"
yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/pocket.yaml" >/dev/null

echo "ok"
