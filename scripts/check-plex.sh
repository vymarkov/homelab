#!/usr/bin/env bash
# Static checks for Plex (ADR-057 T1): renders app-template (version from the
# app-plex row) with the repo values in both claim phases, then runs the
# claim-guard script against scratch Preferences.xml files and the liveness
# command against a stubbed PMS. Needs helm, yq and network for the chart.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
values=argocd/apps/plex
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "check-plex: $*" >&2; exit 1; }
row() { yq -r ".[] | select(.name == \"app-plex\") | .$1" argocd/config/features.yaml; }

helm pull "$(row chart)" --repo "$(row chartRepo)" --version "$(row chartVersion)" --untar --untardir "$work" >/dev/null 2>&1 || fail "helm pull"
render() { helm template app-plex "$work/app-template" -n plex -f "$values/values.yaml" --set global.baseDomain=example.test --set global.tsSuffix=-w1 "$@"; }

# A forgotten consumer overlay fails the render.
if render >/dev/null 2>"$work/err"; then fail "empty NFS server must fail the render"; fi
grep -q 'server not set' "$work/err" || fail "unexpected render error: $(cat "$work/err")"
if render --set persistence.media.server=192.0.2.10 >/dev/null 2>&1; then fail "empty NFS path must fail the render"; fi

# The two consumer overlay states (docs/rollouts/ADR-057-plex-media-server.md).
cat >"$work/phase1.yaml" <<'YAML'
persistence:
  media:
    server: 192.0.2.10
    path: /mnt/tank/media
YAML
cat >"$work/phase2.yaml" <<'YAML'
defaultPodOptions:
  hostNetwork: true
controllers:
  main:
    initContainers:
      claim-guard:
        env:
          PLEX_REQUIRE_CLAIMED: "true"
YAML
phase1=$(render -f "$work/phase1.yaml")
phase2=$(render -f "$work/phase1.yaml" -f "$work/phase2.yaml")
k3d=$(render -f "$values/values-k3d.yaml")

pod() { yq 'select(.kind == "Deployment") | .spec.template.spec' <<<"$1"; }
want() { yq -e "$2" <<<"$1" >/dev/null || fail "$3"; }
guard='.initContainers[] | select(.name == "claim-guard") | .env[] | select(.name == "PLEX_REQUIRE_CLAIMED") | .value'

# The main container's value is derived from the guard's: the overlay sets one key.
main_env='.containers[0].env[] | select(.name == "PLEX_REQUIRE_CLAIMED") | .value'
for out in "$phase1" "$k3d"; do
  want "$(pod "$out")" '(.hostNetwork // false) == false' "phase 1 must not use the host network"
  [[ $(yq -r "$guard" <<<"$(pod "$out")") == false ]] || fail "phase 1 must not require the claim"
  [[ $(yq -r "$main_env" <<<"$(pod "$out")") == false ]] || fail "phase 1 main container must not require the claim"
done
want "$(pod "$phase2")" '.hostNetwork == true and .dnsPolicy == "ClusterFirstWithHostNet"' "phase 2 host network and DNS policy"
[[ $(yq -r "$guard" <<<"$(pod "$phase2")") == true ]] || fail "phase 2 must require the claim"
[[ $(yq -r "$main_env" <<<"$(pod "$phase2")") == true ]] || fail "phase 2 main container must require the claim"

for out in "$phase1" "$phase2" "$k3d"; do
  d=$(yq 'select(.kind == "Deployment")' <<<"$out")
  p=$(pod "$out")
  want "$d" '.metadata.name == "app-plex" and .spec.strategy.type == "Recreate" and .spec.replicas == 1' "Deployment name, strategy or replicas"
  want "$d" '(.metadata.annotations // {}) | keys | map(select(test("reloader"))) | length == 0' "no Reloader annotation: nothing is read"
  want "$p" '.automountServiceAccountToken == false and .enableServiceLinks == false' "no ServiceAccount token, no service links"
  [[ $(yq '[.. | select(has("secretKeyRef") or has("configMapKeyRef") or has("secretRef") or has("configMapRef") or has("secret") or has("configMap") or has("envFrom") or has("projected"))] | length' <<<"$p") == 0 ]] \
    || fail "the pod must read no Secret or ConfigMap"
  want "$p" '[.containers[0] | (.startupProbe, .readinessProbe) | select(.httpGet.path == "/identity" and .httpGet.port == 32400)] | length == 2' "startup and readiness /identity probes"
  want "$p" '.containers[0].livenessProbe | ((.exec.command[6] | contains("http://127.0.0.1:32400/identity")) and .periodSeconds == 10 and .failureThreshold == 3 and .timeoutSeconds == 10)' "liveness claim check"
  [[ $(yq '.containers[0].livenessProbe.exec.command[2]' <<<"$p") == "$(yq '.containers[0].args[0]' <<<"$p")" ]] || fail "liveness must run the claim-guard script"
  # A container restart does not re-run init containers, so main guards itself.
  [[ $(yq '.containers[0].args[0]' <<<"$p") == "$(yq '.initContainers[] | select(.name == "claim-guard") | .args[0]' <<<"$p")" ]] \
    || fail "the main container must run the claim-guard script"
  want "$p" '.containers[0] | ((.command | join(" ")) == "/bin/sh -ec" and (.args | length) == 3 and .args[1] == "claim-guard" and .args[2] == "/init")' "main must end in /init through the guard"
  want "$p" '.containers[0].startupProbe | (.periodSeconds == 10 and .failureThreshold == 180)' "startup budget"
  want "$p" '.containers[0].volumeMounts[] | select(.mountPath == "/data/media") | .readOnly == true' "/data/media must be read-only"
  want "$p" '.containers[0].env[] | select(.name == "ADVERTISE_IP") | .value == "https://plex-w1.example.test:443"' "ADVERTISE_IP"
  [[ $(yq '[.containers[0].env[] | select(.name == "PLEX_CLAIM" or .name == "ALLOWED_NETWORKS")] | length' <<<"$p") == 0 ]] || fail "PLEX_CLAIM and ALLOWED_NETWORKS must stay unset"
  for c in '.containers[0]' '.initContainers[] | select(.name == "claim-guard")'; do
    want "$p" "$c | .securityContext | ((.allowPrivilegeEscalation == false) and (.seccompProfile.type == \"RuntimeDefault\") and ((.capabilities.drop | join(\",\")) == \"ALL\"))" "hardening: $c"
  done
  [[ $(yq -r '.containers[0].securityContext.capabilities.add | sort | join(",")' <<<"$p") == CHOWN,KILL,SETGID,SETUID ]] || fail "capability set"
  want "$p" '(.hostPID != true) and (.hostIPC != true) and (([.. | select(has("hostPath") or has("privileged"))] | length) == 0)' "no hostPID, hostIPC, hostPath or privileged"
  want "$out" 'select(.kind == "Service") | ((.metadata.name == "app-plex") and (.spec.ports[0].port == 32400))' "Service app-plex:32400"
  want "$out" 'select(.kind == "PersistentVolumeClaim") | .metadata.annotations["argocd.argoproj.io/sync-options"] == "Delete=false,Prune=false"' "config PVC must not be pruned"
done
want "$(pod "$phase1")" '.volumes[] | select(.name == "media") | .nfs | ((.server == "192.0.2.10") and (.path == "/mnt/tank/media"))' "media must be NFS outside k3d"

# The guard itself: it must refuse without a token and never print one.
yq -r 'select(.kind == "Deployment") | .spec.template.spec.initContainers[] | select(.name == "claim-guard") | .args[0]' <<<"$phase1" >"$work/guard.sh"
dir="$work/config/Library/Application Support/Plex Media Server"
sed -i "s#/config/#$work/config/#" "$work/guard.sh"
guard_run() { PLEX_REQUIRE_CLAIMED=$1 sh -e "$work/guard.sh" >"$work/out" 2>&1; }
prefs() { mkdir -p "$dir"; printf '<?xml version="1.0" encoding="utf-8"?>\n<Preferences %s/>\n' "$1" >"$dir/Preferences.xml"; }

guard_run false || fail "guard: empty /config passes when the claim is not required"
guard_run true && fail "guard: empty /config must be refused"
guard_run True && fail "guard: any value but false requires the claim"
prefs 'MachineIdentifier="m"'; guard_run true && fail "guard: unclaimed Preferences.xml must be refused"
prefs 'PlexOnlineToken=""'; guard_run true && fail "guard: empty token must be refused"
prefs 'MachineIdentifier="m" PlexOnlineToken="s3cret-token"'; guard_run true || fail "guard: claimed server must pass"
grep -q 's3cret' "$work/out" && fail "guard printed the token"
# As the main container's entrypoint it execs its arguments, only when it passes.
PLEX_REQUIRE_CLAIMED=true sh -ec "$(cat "$work/guard.sh")" claim-guard echo started >"$work/out" 2>&1
grep -qx started "$work/out" || fail "guard: must exec the entrypoint when claimed"
prefs 'MachineIdentifier="m"'
PLEX_REQUIRE_CLAIMED=true sh -ec "$(cat "$work/guard.sh")" claim-guard echo started >"$work/out" 2>&1 && fail "guard: unclaimed entrypoint must be refused"
grep -qx started "$work/out" && fail "guard: ran the entrypoint although unclaimed"

# The whole liveness command (guard script, then the PMS checks) against a stub
# curl. CLAIMED empty = no answer; PREFS = status of /:/prefs without a token.
live_cmd=()
n=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].livenessProbe.exec.command | length' <<<"$phase1")
for ((i = 0; i < n; i++)); do
  arg=$(yq -r "select(.kind == \"Deployment\") | .spec.template.spec.containers[0].livenessProbe.exec.command[$i]" <<<"$phase1")
  live_cmd+=("${arg//\/config\//$work/config/}")
done
mkdir "$work/bin"
cat >"$work/bin/curl" <<'STUB'
#!/bin/sh
[ -n "$CLAIMED" ] || exit 7
for url; do :; done
case $url in
  http://127.0.0.1:32400/identity) echo "<MediaContainer size=\"0\" claimed=\"$CLAIMED\"></MediaContainer>" ;;
  http://127.0.0.1:32400/:/prefs) printf '%s' "$PREFS" ;;
  *) exit 3 ;;
esac
STUB
chmod +x "$work/bin/curl"
live_run() { PATH="$work/bin:$PATH" PLEX_REQUIRE_CLAIMED=$1 CLAIMED=$2 PREFS=$3 "${live_cmd[@]}" >/dev/null 2>&1; }
prefs 'PlexOnlineToken="s3cret-token"'
live_run true 1 401 || fail "liveness: claimed server must pass"
live_run true 0 401 || fail "liveness: token kept and auth still on (plex.tv unreachable) must pass"
live_run true 0 200 && fail "liveness: unclaimed and open must fail"
live_run True 0 200 && fail "liveness: any value but false requires the claim"
live_run true "" 401 && fail "liveness: no answer must fail"
prefs 'PlexOnlineToken=""' # what PMS leaves when plex.tv rejects the token
live_run true 0 200 && fail "liveness: dropped token must fail"
live_run true 0 401 && fail "liveness: dropped token must fail even if auth is still on"
live_run false 0 200 || fail "liveness: phase 1 must pass while unclaimed"
live_run false "" 200 && fail "liveness: phase 1 must fail without an answer"
echo "check-plex: ok"
