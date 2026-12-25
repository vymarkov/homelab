#!/usr/bin/env bash
# Renders argocd/bootstrap/applicationset.yaml templatePatch with Go
# text/template + sprig (missingkey=error), same as the ApplicationSet controller.
# Helm is not used here (helm template is for charts only).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
patch=$(yq -r '.spec.templatePatch' "$root/argocd/bootstrap/applicationset.yaml")
render_pkg="$root/scripts/homepage-appset-render"

# CI installs Go with jdx/mise-action (mise.toml). Locally: Go 1.24+ on PATH (not via curl).
if ! command -v go >/dev/null 2>&1; then
  echo "go is required on PATH (CI: jdx/mise-action; local: mise install)" >&2
  exit 1
fi

for field in name group icon description host podSelector; do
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

# ADR-035: cluster parameters come from generator values, not literals.
for field in baseDomain tsSuffix; do
  if ! grep -q ".values.${field}" <<<"$patch"; then
    echo "templatePatch does not reference .values.${field}" >&2
    exit 1
  fi
done

if ! grep -q 'toJson' <<<"$patch"; then
  echo "templatePatch does not pipe homepage values through toJson" >&2
  exit 1
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
printf '%s\n' "$patch" > "$tmpdir/patch.tmpl"

# Base git generator values (ADR-035) as the controller merges them into each
# features.yaml item; sample cluster parameters, not a real domain.
gen_values() { printf 'values:\n  baseDomain: example.test\n  tsSuffix: -w1\n  pocketIdClients: ""\n  pocketIdStoreClientSecret: "true"\n  codeRepoUrl: https://example.test/code.git\n  codeRevision: v9.9.9\n  overlayRepoUrl: ""\n  overlayRevision: HEAD\n  overlayPath: overlay\n  secretsBackend: sops\n  esoSopsCutover: "false"\n'; }

render() {
  local name="$1"
  local item="$2"
  printf '%s\n' "$item" > "$tmpdir/${name}.item.yaml"
  # The controller merges the generator values into every item (Phase 2: code repo).
  yq -i '.values.codeRepoUrl = (.values.codeRepoUrl // "https://example.test/code.git") | .values.codeRevision = (.values.codeRevision // "v9.9.9") | .values.pocketIdClients = (.values.pocketIdClients // "") | .values.pocketIdStoreClientSecret = (.values.pocketIdStoreClientSecret // "true") | .values.overlayRepoUrl = (.values.overlayRepoUrl // "") | .values.overlayRevision = (.values.overlayRevision // "HEAD") | .values.overlayPath = (.values.overlayPath // "overlay") | .values.secretsBackend = (.values.secretsBackend // "sops") | .values.esoSopsCutover = (.values.esoSopsCutover // "false")' "$tmpdir/${name}.item.yaml"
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
values:
  baseDomain: example.test
  tsSuffix: -w1
homepage:
  name: Home
  group: Tools
  icon: home.png
  description: Demo
  host: home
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
values:
  baseDomain: example.test
  tsSuffix: -w1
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
  host: linkding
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
  host: dir
  podSelector: app.kubernetes.io/instance=app-dir
EOF
)"

yq -e '.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/demo/values.yaml"' "$tmpdir/plain.yaml" >/dev/null
yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/plain.yaml" >/dev/null
# Phase 2: code repo URL and revision come from generator values.
yq -e '(.spec.sources[1].repoURL == "https://example.test/code.git") and (.spec.sources[1].targetRevision == "v9.9.9")' "$tmpdir/plain.yaml" >/dev/null

# Spec 2026-11-22 (#119): a helm row with secretsPath gets a third (directory)
# source from the code repo; a row without it keeps exactly two sources.
yq -e '.spec.sources | length == 2' "$tmpdir/plain.yaml" >/dev/null
render with-secrets "$(cat << 'EOF'
name: app-with-secrets
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
secretsPath: argocd/apps/demo/secrets
EOF
)"
yq -e '.spec.sources | length == 3' "$tmpdir/with-secrets.yaml" >/dev/null
yq -e '(.spec.sources[2].repoURL == "https://example.test/code.git") and (.spec.sources[2].targetRevision == "v9.9.9") and (.spec.sources[2].path == "argocd/apps/demo/secrets")' "$tmpdir/with-secrets.yaml" >/dev/null
render with-eso-secrets "$(cat << 'EOF'
name: app-with-secrets
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
secretsPath: argocd/apps/demo/secrets
esoSecretsPath: argocd/apps/demo/externalsecrets
values:
  secretsBackend: eso
  esoSopsCutover: "true"
EOF
)"
yq -e '.spec.sources[2].path == "argocd/apps/demo/externalsecrets"' "$tmpdir/with-eso-secrets.yaml" >/dev/null
# ADR-052 D9: backend eso alone (cutover false) keeps the SopsSecret path.
render eso-no-cutover "$(cat << 'EOF'
name: app-with-secrets
autoSync: "true"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
secretsPath: argocd/apps/demo/secrets
esoSecretsPath: argocd/apps/demo/externalsecrets
values:
  secretsBackend: eso
  esoSopsCutover: "false"
EOF
)"
yq -e '.spec.sources[2].path == "argocd/apps/demo/externalsecrets"' "$tmpdir/eso-no-cutover.yaml" >/dev/null
if grep -qE 'PrunePropagationPolicy=orphan|Force=true' "$tmpdir/eso-no-cutover.yaml"; then
  echo "cutover false must not add orphan prune or Force" >&2
  exit 1
fi
# Cutover true: ExternalSecret path and orphan prune in the same render.
render eso-cutover "$(cat << 'EOF'
name: app-with-secrets
autoSync: "true"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
secretsPath: argocd/apps/demo/secrets
esoSecretsPath: argocd/apps/demo/externalsecrets
values:
  secretsBackend: eso
  esoSopsCutover: "true"
EOF
)"
yq -e '.spec.sources[2].path == "argocd/apps/demo/externalsecrets"' "$tmpdir/eso-cutover.yaml" >/dev/null
yq -e '.spec.syncPolicy.syncOptions | (contains(["PrunePropagationPolicy=orphan"]) and contains(["Force=true"]))' "$tmpdir/eso-cutover.yaml" >/dev/null
# Cutover true on the sops backend (not reachable from Terraform) must not switch paths.
render sops-cutover "$(cat << 'EOF'
name: app-with-secrets
autoSync: "true"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
secretsPath: argocd/apps/demo/secrets
esoSecretsPath: argocd/apps/demo/externalsecrets
values:
  secretsBackend: sops
  esoSopsCutover: "true"
EOF
)"
yq -e '.spec.sources[2].path == "argocd/apps/demo/secrets"' "$tmpdir/sops-cutover.yaml" >/dev/null
# app-homepage (directory source) from the real features.yaml row.
hp_render() {
  local name="$1"
  yq -e '.[] | select(.name == "app-homepage")' "$root/argocd/config/features.yaml" > "$tmpdir/$name.item.yaml"
  yq -i "$2" "$tmpdir/$name.item.yaml"
  yq -i '.values.codeRepoUrl = "https://example.test/code.git" | .values.codeRevision = "v9.9.9" | .values.overlayRepoUrl = "" | .values.overlayRevision = "HEAD" | .values.overlayPath = "overlay"' "$tmpdir/$name.item.yaml"
  (cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/$name.item.yaml") > "$tmpdir/$name.yaml"
}
# eso backend, cutover false: homepage-eso (steady state).
hp_render hp-eso-no-cutover '.values = {"secretsBackend": "eso", "esoSopsCutover": "false"}'
yq -e '(.spec.source.path == "argocd/apps/homepage-eso") and (.spec.source.repoURL == "https://example.test/code.git")' "$tmpdir/hp-eso-no-cutover.yaml" >/dev/null
# Default homepage (no sourceRepoUrl), cutover true: homepage-eso on the code repo.
hp_render hp-eso-cutover '.values = {"secretsBackend": "eso", "esoSopsCutover": "true"}'
yq -e '(.spec.source.path == "argocd/apps/homepage-eso") and (.spec.source.repoURL == "https://example.test/code.git")' "$tmpdir/hp-eso-cutover.yaml" >/dev/null
yq -e '.spec.syncPolicy.syncOptions | contains(["PrunePropagationPolicy=orphan"])' "$tmpdir/hp-eso-cutover.yaml" >/dev/null
# Consumer source override (sourceRepoUrl + overlay sourcePath), cutover true:
# the overlay path and repo stay; the overlay remote-bases homepage-eso itself.
hp_render hp-override-cutover '.sourceRepoUrl = "https://example.test/overlay.git" | .sourceRevision = "main" | .sourcePath = "apps/homepage" | .values = {"secretsBackend": "eso", "esoSopsCutover": "true"}'
yq -e '(.spec.source.path == "apps/homepage") and (.spec.source.repoURL == "https://example.test/overlay.git") and (.spec.source.targetRevision == "main")' "$tmpdir/hp-override-cutover.yaml" >/dev/null
if grep -q 'argocd/apps/homepage-eso' "$tmpdir/hp-override-cutover.yaml"; then
  echo "app-homepage with a source override must keep its overlay path after cutover" >&2
  exit 1
fi
yq -e '.spec.syncPolicy.syncOptions | contains(["PrunePropagationPolicy=orphan"])' "$tmpdir/hp-override-cutover.yaml" >/dev/null
yq -e '(.spec.sources[2] | has("chart") | not) and (.spec.sources[2] | has("ref") | not)' "$tmpdir/with-secrets.yaml" >/dev/null
for app in app-atuin:atuin platform-pocket-id:pocket-id platform-coder:coder app-backstage:backstage app-onetimesecret:onetimesecret; do
  row=${app%%:*}; dir=${app##*:}
  yq -e ".[] | select(.name == \"$row\")" "$root/argocd/config/features.yaml" > "$tmpdir/$row.item.yaml"
  gen_values >> "$tmpdir/$row.item.yaml"
  (cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/$row.item.yaml") > "$tmpdir/$row.yaml"
  yq -e ".spec.sources[2].path == \"argocd/apps/$dir/secrets\"" "$tmpdir/$row.yaml" >/dev/null
done
if yq -e '.[] | select(.name | test("-secrets$"))' "$root/argocd/config/features.yaml" >/dev/null 2>&1; then
  echo "features.yaml still has a separate *-secrets Application (use secretsPath)" >&2
  exit 1
fi

cp "$tmpdir/home.yaml" "$tmpdir/home-without.yaml"
yq -i 'del(.spec.sources[0].helm.valuesObject.ingress)' "$tmpdir/home-without.yaml"
diff -u "$tmpdir/home-no-block.yaml" "$tmpdir/home-without.yaml"
# Every app-template app gets the cluster parameters, homepage block or not.
yq -e '.spec.sources[0].helm.valuesObject.global.baseDomain == "example.test"' "$tmpdir/home-no-block.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.global.tsSuffix == "-w1"' "$tmpdir/home-no-block.yaml" >/dev/null

href=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/href"]' "$tmpdir/home.yaml")
selector=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/pod-selector"]' "$tmpdir/home.yaml")
enabled=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/enabled"]' "$tmpdir/home.yaml")
name=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/name"]' "$tmpdir/home.yaml")
test "$href" = "https://home-w1.example.test"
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
yq -e '(.spec.source.repoURL == "https://example.test/code.git") and (.spec.source.targetRevision == "v9.9.9")' "$tmpdir/directory.yaml" >/dev/null

# ADR-040: consumer overlay values, opt-in per app (overlayValues marker from
# the argocd_overlay_apps list generator). Unlisted apps render unchanged.
plain_item='name: app-plain
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml'
ov_values='values:
  overlayRepoUrl: https://example.test/overlay.git
  overlayRevision: v1.2.3
  overlayPath: overlay/prod'
render plain-vars "$plain_item
$ov_values"
diff -u "$tmpdir/plain.yaml" "$tmpdir/plain-vars.yaml"
render listed "$plain_item
overlayValues: \"true\"
$ov_values"
yq -e '(.spec.sources | length) == 3' "$tmpdir/listed.yaml" >/dev/null
yq -e '.spec.sources[2] | ((.repoURL == "https://example.test/overlay.git") and (.targetRevision == "v1.2.3") and (.ref == "overlay") and (keys | length == 3))' "$tmpdir/listed.yaml" >/dev/null
# shellcheck disable=SC2016 # literal Argo $ref paths, not shell
{
  yq -e '.spec.sources[0].helm.valueFiles[-1] == "$overlay/overlay/prod/app-plain.yaml"' "$tmpdir/listed.yaml" >/dev/null
  yq -e '.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/demo/values.yaml"' "$tmpdir/listed.yaml" >/dev/null
}
yq -e '.spec.sources[0].helm | has("ignoreMissingValueFiles") | not' "$tmpdir/listed.yaml" >/dev/null
render listed-valuefiles "$plain_item
valueFiles:
  - values-k3d.yaml
overlayValues: \"true\"
$ov_values"
# shellcheck disable=SC2016 # literal Argo $ref paths, not shell
yq -e '(.spec.sources[0].helm.valueFiles | join(",")) == "$values/argocd/apps/demo/values.yaml,$values/argocd/apps/demo/values-k3d.yaml,$overlay/overlay/prod/app-plain.yaml"' "$tmpdir/listed-valuefiles.yaml" >/dev/null
render listed-no-url "$plain_item
overlayValues: \"true\""
diff -u "$tmpdir/plain.yaml" "$tmpdir/listed-no-url.yaml"
render directory-listed "$(cat << 'EOF'
name: app-dir
autoSync: "false"
sourceKind: directory
sourcePath: argocd/apps/dir
homepage:
  name: Dir
  group: Tools
  icon: dir.png
  description: Should not render
  host: dir
  podSelector: app.kubernetes.io/instance=app-dir
overlayValues: "true"
values:
  overlayRepoUrl: https://example.test/overlay.git
  overlayRevision: v1.2.3
  overlayPath: overlay/prod
EOF
)"
# Directory (local chart) apps take the overlay as a multi-source app.
# shellcheck disable=SC2016 # literal Argo $ref paths, not shell
{
  yq -e '(.spec.sources | length) == 2 and (.spec | has("source") | not)' "$tmpdir/directory-listed.yaml" >/dev/null
  yq -e '.spec.sources[0] | ((.path == "argocd/apps/dir") and (.helm.valueFiles | length) == 1 and (.helm.valueFiles[0] == "$overlay/overlay/prod/app-dir.yaml"))' "$tmpdir/directory-listed.yaml" >/dev/null
  yq -e '.spec.sources[1] | ((.repoURL == "https://example.test/overlay.git") and (.targetRevision == "v1.2.3") and (.ref == "overlay"))' "$tmpdir/directory-listed.yaml" >/dev/null
}

# URL without .git and an scp-style URL pass through verbatim.
render scp "$(cat << 'EOF'
name: app-scp
autoSync: "false"
sourceKind: directory
sourcePath: argocd/apps/dir
values:
  codeRepoUrl: git@example.test:x/y
  codeRevision: main
EOF
)"
yq -e '(.spec.source.repoURL == "git@example.test:x/y") and (.spec.source.targetRevision == "main")' "$tmpdir/scp.yaml" >/dev/null

# Per-app source override (argocd_app_source_overrides): merged list-generator
# keys replace the code repo for one directory app; empty keys are ignored.
render override "$(cat << 'EOF'
name: app-dir
autoSync: "false"
sourceKind: directory
sourcePath: overlays/dir
sourceRepoUrl: https://example.test/overlay.git
sourceRevision: main
EOF
)"
yq -e '(.spec.source.repoURL == "https://example.test/overlay.git") and (.spec.source.targetRevision == "main") and (.spec.source.path == "overlays/dir")' "$tmpdir/override.yaml" >/dev/null
render override-empty "$(cat << 'EOF'
name: app-dir
autoSync: "false"
sourceKind: directory
sourcePath: argocd/apps/dir
sourceRepoUrl: ""
sourceRevision: ""
EOF
)"
yq -e '(.spec.source.repoURL == "https://example.test/code.git") and (.spec.source.targetRevision == "v9.9.9")' "$tmpdir/override-empty.yaml" >/dev/null

# Local features.yaml: Atuin carries the ApplicationSet homepage block.
# OneTimeSecret (ADR-028) sets gethomepage annotations in Helm values instead;
# its href tpl()s global.{baseDomain,tsSuffix} (ADR-035), so no profile overrides.
names=$(yq -r '.[] | select(has("homepage")) | .name' "$root/argocd/config/features.yaml")
test "$names" = $'app-atuin'
yq -e '.[] | select(.name == "app-onetimesecret") | has("homepage") | not' "$root/argocd/config/features.yaml" >/dev/null
ots="$root/argocd/apps/onetimesecret"
# shellcheck disable=SC2016 # literal Helm tpl expressions, not shell
{
  test "$(yq -r '.ingress.main.annotations["gethomepage.dev/href"]' "$ots/values.yaml")" = 'https://onetimesecret{{ .Values.global.tsSuffix }}.{{ .Values.global.baseDomain }}'
  test "$(yq -r '.ingress.main.hosts[0].host' "$ots/values.yaml")" = 'onetimesecret{{ .Values.global.tsSuffix }}'
  test "$(yq -r '.ingress.main.tls[0].hosts[0]' "$ots/values.yaml")" = 'onetimesecret{{ .Values.global.tsSuffix }}'
  test "$(yq -r '.ingress.main.hosts[0].host' "$root/argocd/apps/atuin/values.yaml")" = 'atuin{{ .Values.global.tsSuffix }}'
}
for f in "$ots/values-k3d.yaml" "$ots/values-prod.yaml"; do
  yq -e 'has("ingress") | not' "$f" >/dev/null
done
yq -e '.[] | select(.name == "app-atuin") | .homepage.podSelector == "app.kubernetes.io/instance=app-atuin"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "app-atuin") | .homepage.host == "atuin"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "app-atuin" and .homepage.host != null and .homepage.podSelector != null and .homepage.name != null)' "$root/argocd/config/features.yaml" >/dev/null

# Generator output: features.yaml entry + base git generator values.
{
  yq -e '.[] | select(.name == "app-atuin")' "$root/argocd/config/features.yaml"
  gen_values
} > "$tmpdir/atuin.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/atuin.item.yaml") > "$tmpdir/atuin.yaml"
yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/enabled"] == "true"' "$tmpdir/atuin.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/pod-selector"] == "app.kubernetes.io/instance=app-atuin"' "$tmpdir/atuin.yaml" >/dev/null
rendered_href=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/href"]' "$tmpdir/atuin.yaml")
test "$rendered_href" = "https://atuin-w1.example.test"

yq -e '.[] | select(.name == "platform-pocket-id")' "$root/argocd/config/features.yaml" > "$tmpdir/pocket.item.yaml"
gen_values >> "$tmpdir/pocket.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/pocket.item.yaml") > "$tmpdir/pocket.yaml"
# app-template without a homepage block: cluster parameters only (ADR-035).
yq -e '.spec.sources[0].helm.valuesObject.global.baseDomain == "example.test"' "$tmpdir/pocket.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject | has("ingress") | not' "$tmpdir/pocket.yaml" >/dev/null

yq -e '.[] | select(.name == "self-hosted-github-runners")' "$root/argocd/config/features.yaml" > "$tmpdir/gha-scaleset.item.yaml"
gen_values >> "$tmpdir/gha-scaleset.item.yaml"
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
gen_values >> "$tmpdir/cnpg.item.yaml"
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

# ADR-035: Git ships empty cluster parameters; Terraform patches them in.
appset="$root/argocd/bootstrap/applicationset.yaml"
roster="$root/argocd/bootstrap/hermes-roster-applicationset.yaml"
yq -e '.spec.generators[0].merge.generators[0].git.values | ((.baseDomain == "") and (.tsSuffix == ""))' "$appset" >/dev/null
# ADR-036: public-edge keys default off/empty in Git (a missing key would make
# Terraform's replace add it silently and break missingkey=error renders).
yq -e '.spec.generators[0].merge.generators[0].git.values | ((.cloudflarePublicEnabled == "false") and (.publicDomain == "") and (.atuinPublicSubdomain == "") and (.cloudflareAccountId == "") and (.pocketIdClients == ""))' "$appset" >/dev/null

# ADR-036: clusterParams directory app (local chart) gets every value as
# helm valuesObject.global; other directory apps get no helm block.
yq -e '.[] | select(.name == "platform-cloudflare-public-edge")' "$root/argocd/config/features.yaml" > "$tmpdir/edge.item.yaml"
printf 'values:\n  baseDomain: example.test\n  tsSuffix: -w1\n  cloudflarePublicEnabled: "true"\n  publicDomain: example.org\n  atuinPublicSubdomain: atuin\n  cloudflareAccountId: acc\n  pocketIdClients: "coder,argocd"\n  pocketIdStoreClientSecret: "true"\n  codeRepoUrl: https://example.test/code.git\n  codeRevision: v9.9.9\n  overlayRepoUrl: ""\n  overlayRevision: HEAD\n  overlayPath: overlay\n  secretsBackend: sops\n  esoSopsCutover: "false"\n' >> "$tmpdir/edge.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/edge.item.yaml") > "$tmpdir/edge.yaml"
eg='.spec.source.helm.valuesObject.global'
yq -e ".spec.source.path == \"helm/charts/cloudflare-public-edge\"" "$tmpdir/edge.yaml" >/dev/null
yq -e "($eg.cloudflarePublicEnabled == \"true\") and ($eg.publicDomain == \"example.org\") and ($eg.atuinPublicSubdomain == \"atuin\") and ($eg.cloudflareAccountId == \"acc\") and ($eg.baseDomain == \"example.test\")" "$tmpdir/edge.yaml" >/dev/null
yq -e '.syncPolicy.syncOptions[] | select(. == "CreateNamespace=false")' <(yq '.spec' "$tmpdir/edge.yaml") >/dev/null
yq -e "$eg.pocketIdClients == \"coder,argocd\"" "$tmpdir/edge.yaml" >/dev/null

# ADR-037: the clients row is a clusterParams directory chart that waits for the
# operator's CRDs (SkipDryRunOnMissingResource + retry); every other row has neither.
yq -e '.[] | select(.name == "platform-pocket-id-clients") | ((.clusterParams == "true") and (.waitForCrds == "true") and (.enabled == "true"))' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "platform-pocket-id-clients")' "$root/argocd/config/features.yaml" > "$tmpdir/clients.item.yaml"
printf 'values:\n  baseDomain: example.test\n  tsSuffix: -w1\n  cloudflarePublicEnabled: "false"\n  publicDomain: ""\n  atuinPublicSubdomain: ""\n  cloudflareAccountId: ""\n  pocketIdClients: "coder"\n  pocketIdStoreClientSecret: "true"\n  codeRepoUrl: https://example.test/code.git\n  codeRevision: v9.9.9\n  overlayRepoUrl: ""\n  overlayRevision: HEAD\n  overlayPath: overlay\n  secretsBackend: sops\n  esoSopsCutover: "false"\n' >> "$tmpdir/clients.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/clients.item.yaml") > "$tmpdir/clients.yaml"
yq -e '(.spec.source.helm.valuesObject.global.pocketIdClients == "coder") and (.spec.syncPolicy.retry.limit == 5)' "$tmpdir/clients.yaml" >/dev/null
yq -e '.spec.syncPolicy.syncOptions[] | select(. == "SkipDryRunOnMissingResource=true")' "$tmpdir/clients.yaml" >/dev/null
yq -e '(.spec.syncPolicy | has("retry")) | not' "$tmpdir/edge.yaml" >/dev/null

# ADR-037: apps that carry their own Pocket ID CRs. A helm row with clusterParams
# gets global.* (callbacks + adoption switch); an app-template row with
# pocketIdClient gets storeClientSecret=false only while adopting.
item() { # <row> <pocketIdStoreClientSecret> -> rendered patch on stdout
  yq -e ".[] | select(.name == \"$1\")" "$root/argocd/config/features.yaml" > "$tmpdir/pid.item.yaml"
  printf 'values:\n  baseDomain: example.test\n  tsSuffix: -w1\n  cloudflarePublicEnabled: "false"\n  publicDomain: ""\n  atuinPublicSubdomain: ""\n  cloudflareAccountId: ""\n  pocketIdClients: ""\n  pocketIdStoreClientSecret: "%s"\n  codeRepoUrl: https://example.test/code.git\n  codeRevision: v9.9.9\n  overlayRepoUrl: ""\n  overlayRevision: HEAD\n  overlayPath: overlay\n  secretsBackend: sops\n  esoSopsCutover: "false"\n' "$2" >> "$tmpdir/pid.item.yaml"
  (cd "$render_pkg" && go run . "$tmpdir/patch.tmpl" "$tmpdir/pid.item.yaml")
}
pg='.spec.sources[0].helm.valuesObject'
for app in platform-coder app-backstage app-forgejo; do
  item "$app" false | yq -e "($pg.global.pocketIdStoreClientSecret == \"false\") and ($pg.global.tsSuffix == \"-w1\") and (.spec.syncPolicy.retry.limit == 5)" >/dev/null \
    || { echo "$app: clusterParams must pass global.* and waitForCrds a retry" >&2; exit 1; }
done
for app in app-onetimesecret app-vaultwarden app-jellyfin; do
  item "$app" false | yq -e "$pg.rawResources.pocket-id-client.spec.spec.secret.storeClientSecret == false" >/dev/null \
    || { echo "$app: adoption must set storeClientSecret=false" >&2; exit 1; }
  item "$app" true | yq -e "($pg | has(\"rawResources\")) | not" >/dev/null \
    || { echo "$app: storeClientSecret must be left to the values outside adoption" >&2; exit 1; }
done
item platform-reloader false | yq -e '.spec.sources[0].helm | has("valuesObject") | not' >/dev/null \
  || { echo "platform-reloader: a helm row without clusterParams must get no valuesObject" >&2; exit 1; }
yq -e '.[] | select(.name == "platform-cloudflare-operator") | ((.enabled == "true") and (.createNamespace == "false") and ((has("clusterParams")) | not))' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.spec.generators[0].matrix.generators[1].list.elements[0] | ((.baseDomain == "") and (.tsSuffix == "") and (.mcpGatewayUrl == ""))' "$roster" >/dev/null

# hermes-roster: chart does not tpl() hosts, so the templatePatch builds them.
# mcpGatewayUrl feeds the litellm MCP entry; empty omits it (no noisy entry).
{
  cat "$root/argocd/apps/hermes-agent/roster/leader.yaml"
  printf 'profileValues: values-k3d.yaml\nbaseDomain: example.test\ntsSuffix: -w1\nmcpGatewayUrl: http://gw.example.test:4000/mcp\ncodeRepoUrl: https://example.test/code.git\ncodeRevision: v9.9.9\n'
} > "$tmpdir/hermes.item.yaml"
yq -r '.spec.templatePatch' "$roster" > "$tmpdir/hermes.tmpl"
(cd "$render_pkg" && go run . "$tmpdir/hermes.tmpl" "$tmpdir/hermes.item.yaml") > "$tmpdir/hermes.yaml"
hv='.spec.sources[0].helm.valuesObject'
yq -e '(.spec.sources[1].repoURL == "https://example.test/code.git") and (.spec.sources[1].targetRevision == "v9.9.9")' "$tmpdir/hermes.yaml" >/dev/null
yq -e "$hv.dashboard.publicUrl == \"https://hermes-w1.example.test\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e "$hv.ingress.annotations[\"gethomepage.dev/href\"] == \"https://hermes-w1.example.test\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e "($hv.ingress.hosts[0].host == \"hermes-w1\") and ($hv.ingress.tls[0].hosts[0] == \"hermes-w1\")" "$tmpdir/hermes.yaml" >/dev/null
yq -e "$hv.extraResources[0].spec.rules[0].host == \"hermes-api-w1\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e "$hv.extraResources[0].spec.tls[0].hosts[0] == \"hermes-api-w1\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e "$hv.extraResources[0].metadata.name == \"hermes-leader-api\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.config.mcp_servers.litellm.url == "http://gw.example.test:4000/mcp"' "$tmpdir/hermes.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.config.mcp_servers.litellm.headers["x-litellm-api-key"] == "Bearer ${MCP_GATEWAY_KEY}"' "$tmpdir/hermes.yaml" >/dev/null
yq -e '.spec.sources[0].helm.valuesObject.config.mcp_servers.litellm.enabled == "true"' "$tmpdir/hermes.yaml" >/dev/null
# ADR-037: hermes carries its Pocket ID CRs in the roster's extraResources; the
# ApplicationSet interpolates the per-cluster callback URL. Public client: no
# Secret (the operator writes none); the dashboard OIDC env reads none.
hvc='.spec.sources[0].helm.valuesObject.extraResources[2]'
yq -e "$hv.extraResources[1].kind == \"PocketIDUserGroup\" and $hv.extraResources[1].metadata.namespace == \"pocket-id\" and $hv.extraResources[1].spec.name == \"hermes-users\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e "$hvc.metadata.name == \"hermes\" and $hvc.metadata.namespace == \"platform-apps\" and $hvc.spec.isPublic == true and $hvc.spec.pkceEnabled == true and $hvc.spec.secret.enabled == false and $hvc.spec.callbackUrls[0] == \"https://hermes-w1.example.test/auth/callback\" and $hvc.spec.allowedUserGroups[0].name == \"hermes-users\"" "$tmpdir/hermes.yaml" >/dev/null
yq -e '.spec.syncPolicy.syncOptions[] | select(. == "SkipDryRunOnMissingResource=true")' "$tmpdir/hermes.yaml" >/dev/null
yq -e '.spec.syncPolicy.retry.limit == 5' "$tmpdir/hermes.yaml" >/dev/null
{
  cat "$root/argocd/apps/hermes-agent/roster/leader.yaml"
  printf 'profileValues: values-k3d.yaml\nbaseDomain: example.test\ntsSuffix: -w1\nmcpGatewayUrl: ""\ncodeRepoUrl: https://example.test/code.git\ncodeRevision: v9.9.9\n'
} > "$tmpdir/hermes-nogw.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/hermes.tmpl" "$tmpdir/hermes-nogw.item.yaml") > "$tmpdir/hermes-nogw.yaml"
yq -e "$hv | (has(\"config\") | not)" "$tmpdir/hermes-nogw.yaml" >/dev/null

# ADR-037: a second roster entry must not re-render the dashboard Pocket ID
# CRs (two Applications would fight over the same resource); only the leader
# does.
{
  printf 'name: worker2\nrole: worker\nreleaseName: hermes-worker2\nenabled: "true"\nhost: hermes2\napiHost: hermes2-api\n'
  printf 'profileValues: values-k3d.yaml\nbaseDomain: example.test\ntsSuffix: -w1\nmcpGatewayUrl: http://gw.example.test:4000/mcp\ncodeRepoUrl: https://example.test/code.git\ncodeRevision: v9.9.9\n'
} > "$tmpdir/hermes-worker.item.yaml"
(cd "$render_pkg" && go run . "$tmpdir/hermes.tmpl" "$tmpdir/hermes-worker.item.yaml") > "$tmpdir/hermes-worker.yaml"
crs=$(yq "$hv.extraResources // [] | map(select(.kind == \"PocketIDUserGroup\" or .kind == \"PocketIDOIDCClient\")) | length" "$tmpdir/hermes-worker.yaml")
if [ "$crs" != "0" ]; then
  echo "a non-leader roster entry re-rendered a Pocket ID CR" >&2
  exit 1
fi
yq -e "$hv | (has(\"extraResources\"))" "$tmpdir/hermes-worker.yaml" >/dev/null \
  || { echo "a non-leader roster entry lost its own extraResources (ingress)" >&2; exit 1; }

# No tailnet, worker or base-domain literal in Argo config/values (comments
# excluded). Hosts end in {{ baseDomain }}, so any literal .ts.net is a
# hard-coded base domain.
if grep -rnE '\btail[0-9a-f]{6,}\b|homelab-sandbox-[0-9]+|\.ts\.net\b' "$root/argocd" | grep -vE ':[0-9]+:[[:space:]]*#'; then
  echo "argocd/ must not hard-code a tailnet, base domain or worker name (ADR-035)" >&2
  exit 1
fi

echo "ok"
