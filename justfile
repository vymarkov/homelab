justfile_min_version := "1.40.0"

gh := require("gh")
yq := require("yq")
docker := require("docker")
bash := require("bash")
k3d := require("k3d")
kubectl := require("kubectl")

gh_min_version := "^2.90.0"
gh_version := shell("gh version | awk 'NR==1 {print $3}'")

kubeconfig := env_var_or_default("K3D_KUBECONFIG", justfile_directory() + "/kubeconfig")

[private]
default:
    @just --list
    @just check-gh-version

[private]
check-gh-version version=(gh_version):
    {{ assert(semver_matches(version, gh_min_version) == "true", "failed: gh " + version + " does not satisfy " + gh_min_version + ". Update GitHub CLI in devbox.json (for example, set gh@latest), then run devbox update.") }}

[group('dotenv')]
decrypt-dotenv-file:
  @sops decrypt --input-type dotenv --output-type dotenv .env.enc > .env

[group('dotenv')]
encrypt-dotenv-file:
  @sops encrypt --input-type dotenv --output-type dotenv .env > .env.enc

# Create the local k3d cluster and write its kubeconfig.
[group('k3d')]
k3d-up:
    #!/usr/bin/env bash
    set -euo pipefail
    docker info >/dev/null 2>&1 || { echo "Error: cannot talk to the Docker daemon. Is it running?" >&2; exit 1; }
    name={{quote(env_var_or_default("K3D_CLUSTER_NAME", "homelab-sandbox"))}}
    kubeconfig={{quote(kubeconfig)}}
    {{k3d}} cluster create "$name" \
      --kubeconfig-update-default=false \
      --kubeconfig-switch-context=false \
      --wait
    {{k3d}} kubeconfig get "$name" >"$kubeconfig"
    chmod 600 "$kubeconfig"

# Delete the local k3d cluster and remove the generated kubeconfig.
[group('k3d')]
k3d-down:
    #!/usr/bin/env bash
    set -euo pipefail
    name={{quote(env_var_or_default("K3D_CLUSTER_NAME", "homelab-sandbox"))}}
    kubeconfig={{quote(kubeconfig)}}
    {{k3d}} cluster delete "$name" 2>/dev/null || true
    rm -f "$kubeconfig"

# Show the local k3d cluster and its nodes. Exits non-zero when the cluster is absent.
[group('k3d')]
k3d-status:
    #!/usr/bin/env bash
    set -euo pipefail
    name={{quote(env_var_or_default("K3D_CLUSTER_NAME", "homelab-sandbox"))}}
    kubeconfig={{quote(kubeconfig)}}
    {{k3d}} cluster get "$name"
    if [[ -f "$kubeconfig" ]]; then
      KUBECONFIG="$kubeconfig" {{kubectl}} get nodes
    fi

# Print export lines for KUBECONFIG and KUBE_CONFIG_PATH.
[group('k3d')]
k3d-env:
    #!/usr/bin/env bash
    set -euo pipefail
    printf 'export KUBECONFIG=%q\n' {{quote(kubeconfig)}}
    printf 'export KUBE_CONFIG_PATH=%q\n' {{quote(kubeconfig)}}


