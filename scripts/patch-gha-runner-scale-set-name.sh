#!/usr/bin/env bash
# Apply-time patch for ADR-027 runnerScaleSetName (fail-closed).
# Uses the same kubeconfig as hashicorp/kubernetes: KUBE_CONFIG_PATH, then KUBECONFIG.
set -euo pipefail

if [[ -n "${KUBE_CONFIG_PATH:-}" ]]; then
  export KUBECONFIG="$KUBE_CONFIG_PATH"
fi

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
if [[ -z "${KUBECONFIG:-}" ]]; then
  echo "KUBECONFIG / KUBE_CONFIG_PATH is unset; refusing to patch a guessed cluster" >&2
  exit 1
fi
if [[ ! -r "$KUBECONFIG" ]]; then
  echo "kubeconfig is not readable: $KUBECONFIG" >&2
  exit 1
fi

echo "patching Application self-hosted-github-runners runnerScaleSetName=$name (kubeconfig=$KUBECONFIG context=$(kubectl config current-context))"

for _ in $(seq 1 36); do
  if kubectl -n argocd get application self-hosted-github-runners >/dev/null 2>&1; then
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
  sleep 5
done

echo "Application self-hosted-github-runners not present in namespace argocd after 180s; not skipping" >&2
exit 1
