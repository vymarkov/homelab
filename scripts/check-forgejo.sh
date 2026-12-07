#!/usr/bin/env bash
# Static checks for the Forgejo app (ADR-043): renders the Forgejo chart (version from
# the app-forgejo row in argocd/config/features.yaml) with the repo values, plus the
# k3d and backup layers when present, and asserts the rules the chart cannot enforce.
# Needs helm, yq and network access to code.forgejo.org.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

dir=argocd/apps/forgejo
chart=oci://code.forgejo.org/forgejo-helm/forgejo
version=$(yq '.[] | select(.name == "app-forgejo") | .chartVersion' argocd/config/features.yaml)
[[ -n $version ]] || { echo "FAIL: no app-forgejo row in argocd/config/features.yaml" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
ok()   { echo "ok: $1"; }
fail() { echo "FAIL: $1"; failed=1; }

args=(-f "$dir/values.yaml")
for extra in values-k3d.yaml values-backup.yaml; do
  [[ -f $dir/$extra ]] && args+=(-f "$dir/$extra")
done
helm template app-forgejo "$chart" --version "$version" -n platform-apps "${args[@]}" > "$work/out.yaml" 2> "$work/err" \
  || { cat "$work/err" >&2; fail "helm template"; exit 1; }
ok "helm template ${args[*]}"
out=$work/out.yaml

# One document per file: `select` on a multi-document stream prints once per document.
doc() { yq "select(.kind == \"$1\" and .metadata.name == \"$2\")" "$out" > "$work/$3.yaml"; [[ -s $work/$3.yaml ]]; }
sorted() { tr ',' '\n' | sort -u | paste -sd, -; }
doc Deployment forgejo dep || { fail "no Deployment/forgejo in the render"; exit 1; }
dep=$work/dep.yaml

# Reloader (ADR-015): the annotation names every Secret / ConfigMap the Deployment reads.
want=$(yq '[.. | select(has("secretKeyRef")) | .secretKeyRef.name] + [.spec.template.spec.volumes[] | select(has("secret")) | .secret.secretName] | join(",")' "$dep" | sorted)
have=$(yq '.metadata.annotations["secret.reloader.stakater.com/reload"] // ""' "$dep" | sorted)
[[ $want == "$have" ]] && ok "reloader secret list == read secrets ($want)" || fail "reloader secret list '$have' != read '$want'"
want=$(yq '[.. | select(has("configMapKeyRef")) | .configMapKeyRef.name] + [.spec.template.spec.volumes[] | select(has("configMap")) | .configMap.name] | join(",")' "$dep" | sorted)
have=$(yq '.metadata.annotations["configmap.reloader.stakater.com/reload"] // ""' "$dep" | sorted)
[[ $want == "$have" ]] && ok "reloader configmap list == read configmaps ($want)" || fail "reloader configmap list '$have' != read '$want'"
[[ $(yq '[.spec.template.metadata.annotations | keys | .[] | select(test("reloader"))] | length' "$dep") == 0 ]] && ok "no reloader annotation on the pod template" || fail "reloader annotation on the pod template"

# Repository data must survive an Argo prune / app delete (Argo ignores resource-policy: keep).
doc PersistentVolumeClaim forgejo-data pvc || fail "no PVC forgejo-data"
[[ $(yq '.metadata.annotations["argocd.argoproj.io/sync-options"]' "$work/pvc.yaml") == "Delete=false,Prune=false" ]] \
  && ok "PVC forgejo-data: Delete=false,Prune=false" || fail "PVC forgejo-data lacks Delete=false,Prune=false"

[[ -z $(yq 'select(.kind == "Ingress") | .metadata.name' "$out") ]] && ok "no chart Ingress (Terraform owns it)" || fail "chart renders an Ingress"

img=$(yq '.spec.template.spec.containers[0].image' "$dep")
[[ $img == code.forgejo.org/forgejo/forgejo:*-rootless@sha256:* ]] && ok "image pinned by digest" || fail "image not pinned: $img"

# One database URI: values hold only the type; initPreScript fills the rest (OQ5).
[[ $(yq '.gitea.config.database | keys | join(",")' "$dir/values.yaml") == DB_TYPE ]] && ok "values hold no split database settings" || fail "gitea.config.database has more than DB_TYPE"
doc Secret forgejo-init init || fail "no Secret/forgejo-init"
yq '.stringData["init_directory_structure.sh"]' "$work/init.yaml" > "$work/init.sh"
bash -n "$work/init.sh" && grep -q forgejo_db_dir "$work/init.sh" && ok "rendered init script parses and carries the URI bridge" || fail "rendered init script"
for c in init-directories init-app-ini configure-gitea; do
  yq ".spec.template.spec.initContainers[] | select(.name == \"$c\") | .volumeMounts[].mountPath" "$dep" | grep -qx /env-to-ini-mounts/additionals/zz-db \
    && ok "$c mounts the URI fragment dir" || fail "$c lacks the URI fragment mount"
done
[[ $(yq '[.spec.template.spec.containers[0].volumeMounts[].mountPath | select(test("zz-db"))] | length' "$dep") == 0 ]] \
  && ok "main container does not mount the fragment dir" || fail "main container mounts the fragment dir"

[[ $(yq '.gitea.oauth[0].existingSecret' "$dir/values.yaml") == forgejo-oidc ]] && ok "OIDC client secret by existingSecret" || fail "oauth existingSecret"
if grep -qE "^[[:space:]]*(password|PASSWD|secret|SECRET_KEY)[[:space:]]*:[[:space:]]*[^[:space:]]" "$dir"/values*.yaml; then
  fail "inline secret value in $dir/values*.yaml"
else
  ok "no inline secret values"
fi

# Backup CronJob (values-backup.yaml, ADR-043 D4).
if [[ -f $dir/values-backup.yaml && $(yq 'length' "$dir/values-backup.yaml") != 0 ]]; then
  doc CronJob forgejo-backup cj || fail "no CronJob/forgejo-backup in the render"
  cj=$work/cj.yaml
  spec='.spec.jobTemplate.spec.template.spec'
  [[ $(yq '.spec.schedule' "$cj") == "45 3 * * *" ]] && ok "backup schedule" || fail "backup schedule"
  [[ $(yq '.spec.concurrencyPolicy' "$cj") == Forbid ]] && ok "backup concurrencyPolicy Forbid" || fail "backup concurrencyPolicy"
  aff="$spec.affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution[0]"
  [[ $(yq "$aff.topologyKey" "$cj") == kubernetes.io/hostname && $(yq "$aff.labelSelector.matchLabels[\"app.kubernetes.io/instance\"]" "$cj") == app-forgejo ]] \
    && ok "backup pod pinned to the Forgejo node (RWO PVC)" || fail "backup podAffinity"
  [[ $(yq "[$spec.initContainers[].volumeMounts[] | select(.name == \"data\") | .readOnly] | all" "$cj") == true ]] && ok "backup mounts the PVC read-only" || fail "backup PVC not read-only"
  [[ $(yq "[$spec.containers[].envFrom[].secretRef.name] | join(\",\")" "$cj") == forgejo-backup-s3 ]] && ok "backup reads forgejo-backup-s3" || fail "backup envFrom"
  [[ $(yq "[$spec | (.initContainers[], .containers[]) | .image | select(test(\"@sha256:\") | not)] | length" "$cj") == 0 ]] && ok "backup images pinned by digest" || fail "backup image without digest"
fi

if command -v kubeconform >/dev/null; then
  kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version 1.32.0 "$out" >/dev/null && ok "kubeconform -strict" || fail "kubeconform"
else
  echo "skip: kubeconform not installed"
fi

exit $failed
