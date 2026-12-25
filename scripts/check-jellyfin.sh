#!/usr/bin/env bash
# Static checks for Jellyfin (ADR-056 T1, T3): renders app-template (version from
# the app-jellyfin row) with the repo values, then runs the sso-config init script
# against a scratch config dir. Needs helm, yq, python3 and network for the chart.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
values=argocd/apps/jellyfin
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "check-jellyfin: $*" >&2; exit 1; }
row() { yq -r ".[] | select(.name == \"app-jellyfin\") | .$1" argocd/config/features.yaml; }

helm pull "$(row chart)" --repo "$(row chartRepo)" --version "$(row chartVersion)" --untar --untardir "$work" >/dev/null 2>&1 || fail "helm pull"
render() { helm template app-jellyfin "$work/app-template" -n jellyfin -f "$values/values.yaml" --set global.baseDomain=example.test --set global.tsSuffix=-w1 "$@"; }

# T1: a forgotten consumer overlay fails the render.
if render >/dev/null 2>"$work/err"; then fail "empty NFS server must fail the render"; fi
grep -q 'server not set' "$work/err" || fail "unexpected render error: $(cat "$work/err")"

nfs=$(render --set persistence.media.server=192.0.2.10 --set persistence.media.path=/mnt/tank/media)
k3d=$(render -f "$values/values-k3d.yaml")
for out in "$nfs" "$k3d"; do
  d=$(yq 'select(.kind == "Deployment")' <<<"$out")
  yq -e '.metadata.name == "app-jellyfin" and .spec.strategy.type == "Recreate" and .spec.template.spec.automountServiceAccountToken == false' <<<"$d" >/dev/null || fail "Deployment name, strategy or token"
  want=$(yq -r '[.. | select(has("secretKeyRef")) | .secretKeyRef.name] | unique | join(",")' <<<"$d")
  [[ $want == jellyfin-oidc && $(yq -r '.metadata.annotations["secret.reloader.stakater.com/reload"]' <<<"$d") == "$want" ]] || fail "Reloader annotation must list exactly the Secrets read ($want)"
  yq -e '.spec.template.spec.containers[0].volumeMounts[] | select(.mountPath == "/media") | .readOnly == true' <<<"$d" >/dev/null || fail "/media must be read-only"
  yq -e 'select(.kind == "Service") | .metadata.name == "app-jellyfin" and .spec.ports[0].port == 8096' <<<"$out" >/dev/null || fail "Service app-jellyfin:8096"
  yq -e 'select(.kind == "PersistentVolumeClaim") | .metadata.annotations["argocd.argoproj.io/sync-options"] == "Delete=false,Prune=false"' <<<"$out" >/dev/null || fail "config PVC must not be pruned"
  [[ $(yq -N 'select(.apiVersion == "pocketid.internal/v1alpha1") | .metadata.annotations["argocd.argoproj.io/sync-options"]' <<<"$out" | sort | uniq -c | xargs) == "2 Prune=false,Delete=false" ]] || fail "two Pocket ID CRs with Prune=false,Delete=false"
done
yq -e 'select(.kind == "Deployment") | .spec.template.spec.volumes[] | select(.name == "media") | .nfs.server == "192.0.2.10"' <<<"$nfs" >/dev/null || fail "media must be NFS outside k3d"

# T3: the init script itself, offline, with a stand-in zip.
yq -r 'select(.kind == "Deployment") | .spec.template.spec.initContainers[] | select(.name == "sso-config") | .args[0]' <<<"$nfs" >"$work/init.py"
cfg=$work/config; xml=$cfg/plugins/configurations/SSO-Auth.xml
mkdir -p "$cfg/plugin-cache" "$cfg/plugins/sso-authentication_0.0.1"
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1], "w").writestr("meta.json", "{}")' "$cfg/plugin-cache/sso-authentication_9.9.9.zip"
good=$(sha256sum "$cfg/plugin-cache/sso-authentication_9.9.9.zip" | cut -d' ' -f1)
# https_proxy to a closed port: any download attempt fails at once.
init() { env https_proxy=http://127.0.0.1:9 CONFIG_DIR="$cfg" PLUGIN_VERSION=9.9.9 PLUGIN_SHA256="$good" OIDC_ISSUER_URL=https://idp.example.test OIDC_CLIENT_ID=jellyfin OIDC_CLIENT_SECRET=first "$@" python3 -c "$(cat "$work/init.py")" >/dev/null 2>&1; }
get() { python3 -c 'import sys, xml.etree.ElementTree as E; print(E.parse(sys.argv[1]).findtext("OidConfigs/item/value/PluginConfiguration/" + sys.argv[2]))' "$xml" "$1"; }

init || fail "first render with a cached zip and no network"
[[ $(ls "$cfg/plugins") == $'configurations\nsso-authentication_9.9.9' ]] || fail "old plugin version not removed"
[[ $(get OidSecret) == first && $(get EnableAuthorization) == false && $(get SchemeOverride) == https && $(get DefaultUsernameClaim) == sub && $(stat -c %a "$xml") == 600 ]] || fail "managed fields or file mode"
# The shape Jellyfin 12.4 writes back: indented, with links and unmanaged fields.
cp scripts/testdata/jellyfin/SSO-Auth.xml "$xml"
init OIDC_CLIENT_SECRET=second || fail "update of a Jellyfin-written file"
[[ $(get OidSecret) == second && $(get DefaultUsernameClaim) == sub && $(get CanonicalLinks/item/key/string) == alice && $(get DisablePushedAuthorization) == true ]] || fail "links or unmanaged fields lost"
[[ $(grep -c '<item>' "$xml") -eq 2 ]] || fail "provider duplicated"
init OIDC_CLIENT_SECRET= && fail "empty Secret key must fail"
init PLUGIN_SHA256=0000 && fail "wrong sha256 must fail"
head -c 200 "$xml" >"$work/corrupt"; cp "$work/corrupt" "$xml"
init && fail "corrupt SSO-Auth.xml must fail"
cmp -s "$work/corrupt" "$xml" || fail "corrupt SSO-Auth.xml must stay untouched"
echo "check-jellyfin: ok"
