#!/usr/bin/env bash
# Apply-time patch for ADR-027 runnerScaleSetName (fail-closed).
# Requires KUBE_CONFIG_PATH (same file as hashicorp/kubernetes / just k3d-env).
# Does not honour KUBE_CTX or KUBE_CONFIG_PATHS (the providers would); refuse
# those so we never patch a guessed cluster. Does not fall back to KUBECONFIG
# when KUBE_CONFIG_PATH is unset.
set -euo pipefail

if [[ -n "${KUBE_CTX:-}" || -n "${KUBE_CONFIG_PATHS:-}" ]]; then
  echo "KUBE_CTX / KUBE_CONFIG_PATHS is set; this script only uses KUBE_CONFIG_PATH (just k3d-env). Unset them." >&2
  exit 1
fi
if [[ -z "${KUBE_CONFIG_PATH:-}" ]]; then
  echo "KUBE_CONFIG_PATH is unset; refusing to patch a guessed cluster" >&2
  exit 1
fi
export KUBECONFIG="$KUBE_CONFIG_PATH"

name="${GHA_RUNNER_SCALE_SET_NAME:-}"
if [[ -z "$name" ]]; then
  echo "GHA_RUNNER_SCALE_SET_NAME is empty" >&2
  exit 1
fi
if [[ "$name" == "gha-runners-UNSET" ]]; then
  echo "refusing to patch the git placeholder gha-runners-UNSET" >&2
  exit 1
fi

if ! command -v kubectl >/dev/null 2>&1; then
  echo "kubectl is required on PATH to set runnerScaleSetName=$name (same cluster as KUBE_CONFIG_PATH / kubernetes provider). No silent skip." >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to patch Application helm.parameters" >&2
  exit 1
fi
if [[ ! -r "$KUBE_CONFIG_PATH" ]]; then
  echo "kubeconfig is not readable: $KUBE_CONFIG_PATH" >&2
  exit 1
fi

echo "patching Application self-hosted-github-runners runnerScaleSetName=$name (kubeconfig=$KUBE_CONFIG_PATH context=$(kubectl config current-context))"

err=$(mktemp)
trap 'rm -f "$err"' EXIT

for _ in $(seq 1 36); do
  set +e
  kubectl -n argocd get application self-hosted-github-runners >/dev/null 2>"$err"
  get_ec=$?
  set -e
  if [[ "$get_ec" -eq 0 ]]; then
    patch=$(kubectl -n argocd get application self-hosted-github-runners -o json | GHA_RUNNER_SCALE_SET_NAME="$name" python3 -c '
import json, os, sys
app = json.load(sys.stdin)
name = os.environ["GHA_RUNNER_SCALE_SET_NAME"]
sources = app.get("spec", {}).get("sources") or []
found = False
for src in sources:
    if src.get("chart") == "gha-runner-scale-set":
        helm = src.setdefault("helm", {})
        helm["parameters"] = [{"name": "runnerScaleSetName", "value": name}]
        found = True
if not found:
    sys.stderr.write("Application self-hosted-github-runners has no gha-runner-scale-set source\n")
    sys.exit(1)
print(json.dumps({"spec": {"sources": sources}}))
')
    kubectl -n argocd patch application self-hosted-github-runners --type=merge -p "$patch"
    got=$(kubectl -n argocd get application self-hosted-github-runners -o json | python3 -c '
import json, sys
app = json.load(sys.stdin)
for src in app.get("spec", {}).get("sources") or []:
    if src.get("chart") == "gha-runner-scale-set":
        for p in (src.get("helm") or {}).get("parameters") or []:
            if p.get("name") == "runnerScaleSetName":
                print(p.get("value") or "")
                raise SystemExit
print("")
')
    if [[ "$got" != "$name" ]]; then
      echo "live helm.parameters runnerScaleSetName is '$got', want '$name'" >&2
      exit 1
    fi
    echo "verified runnerScaleSetName=$got"
    exit 0
  fi
  err_text=$(cat "$err")
  if grep -qiE 'not found|NotFound' <<<"$err_text"; then
    sleep 5
    continue
  fi
  echo "kubectl get application self-hosted-github-runners failed (not treating as missing): $err_text" >&2
  exit 1
done

echo "Application self-hosted-github-runners not present in namespace argocd after 180s; not skipping" >&2
exit 1
