justfile_min_version := "1.40.0"

gh := require("gh")
yq := require("yq")
docker := require("docker")
bash := require("bash")
k3d := require("k3d")
kubectl := require("kubectl")

k3d_cluster_name := env_var_or_default("K3D_CLUSTER_NAME", "homelab-sandbox")
k3d_kubeconfig := env_var_or_default("K3D_KUBECONFIG", justfile_directory() + "/kubeconfig")

gh_min_version := "^2.90.0"
gh_version := shell("gh version | awk 'NR==1 {print $3}'")

[private]
default:
    @just --list
    @just check-gh-version

[private]
check-gh-version version=(gh_version):
    {{ assert(semver_matches(version, gh_min_version) == "true", "failed: gh " + version + " does not satisfy " + gh_min_version + ". Update GitHub CLI in devbox.json (for example, set gh@latest), then run devbox update.") }}

decrypt-dotenv-file:
  @sops decrypt --input-type dotenv --output-type dotenv .env.enc > .env

# Create the local k3d cluster and write its kubeconfig.
[group('k3d')]
k3d-up:
    #!/usr/bin/env bash
    set -euo pipefail
    docker info >/dev/null 2>&1 || { echo "Error: cannot talk to the Docker daemon. Is it running?" >&2; exit 1; }
    name={{quote(k3d_cluster_name)}}
    kubeconfig={{quote(k3d_kubeconfig)}}
    if {{k3d}} cluster list 2>/dev/null | awk 'NR > 1 { print $1 }' | grep -qx "$name"; then
      echo "Cluster ${name} already exists; skipping create"
    else
      echo "Creating k3d cluster ${name}"
      {{k3d}} cluster create "$name" \
        --kubeconfig-update-default=false \
        --kubeconfig-switch-context=false \
        --wait
    fi
    # Keep this file out of the default kubeconfig so the homelab context stays put.
    {{k3d}} kubeconfig get "$name" >"$kubeconfig"
    chmod 600 "$kubeconfig"
    printf '\nCluster is up. Point kubectl at it with:\n'
    printf 'export KUBECONFIG=%q\n' "$kubeconfig"
    printf 'export KUBE_CONFIG_PATH=%q\n' "$kubeconfig"
    printf '\nThen:  kubectl get nodes\n\nTear it down when finished: just k3d-down\nTerraform iteration uses ./scripts/talos_cluster.sh, not this cluster.\n'

# Delete the local k3d cluster and remove the generated kubeconfig.
[group('k3d')]
k3d-down:
    #!/usr/bin/env bash
    set -euo pipefail
    name={{quote(k3d_cluster_name)}}
    kubeconfig={{quote(k3d_kubeconfig)}}
    if {{k3d}} cluster list 2>/dev/null | awk 'NR > 1 { print $1 }' | grep -qx "$name"; then
      docker info >/dev/null 2>&1 || { echo "Error: cannot talk to the Docker daemon. Is it running?" >&2; exit 1; }
      echo "Deleting k3d cluster ${name}"
      {{k3d}} cluster delete "$name"
    else
      echo "Cluster ${name} is not present"
    fi
    rm -f "$kubeconfig"
    echo "Removed generated kubeconfig (if any)"

# Show the local k3d cluster and its nodes. Exits non-zero when the cluster is absent.
[group('k3d')]
k3d-status:
    #!/usr/bin/env bash
    set -euo pipefail
    name={{quote(k3d_cluster_name)}}
    kubeconfig={{quote(k3d_kubeconfig)}}
    if {{k3d}} cluster list 2>/dev/null | awk 'NR > 1 { print $1 }' | grep -qx "$name"; then
      {{k3d}} cluster list
    else
      echo "Cluster ${name} is not present" >&2
      exit 1
    fi
    if [[ -f "$kubeconfig" ]]; then
      echo
      KUBECONFIG="$kubeconfig" {{kubectl}} get nodes
    fi

# Print export lines for KUBECONFIG and KUBE_CONFIG_PATH.
[group('k3d')]
k3d-env:
    #!/usr/bin/env bash
    set -euo pipefail
    printf 'export KUBECONFIG=%q\n' {{quote(k3d_kubeconfig)}}
    printf 'export KUBE_CONFIG_PATH=%q\n' {{quote(k3d_kubeconfig)}}


