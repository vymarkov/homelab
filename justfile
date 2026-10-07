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

# Apply terraform-dev through step 2, wait until platform-pocket-id is Healthy,
# then apply step 3 (Pocket ID OIDC clients). Requires just k3d-up first.
[group('k3d')]
provision:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{quote(justfile_directory())}}
    [[ -f terraform-dev/terraform.tfvars ]] || { echo "Missing terraform-dev/terraform.tfvars" >&2; exit 1; }
    [[ -f {{quote(kubeconfig)}} ]] || { echo "Run just k3d-up first" >&2; exit 1; }
    eval "$(just k3d-env)"
    terraform -chdir=terraform-dev init -input=false
    terraform -chdir=terraform-dev apply -auto-approve -var-file=step1.tfvars
    terraform -chdir=terraform-dev apply -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars
    pass="$(terraform -chdir=terraform-dev output -raw argocd_admin_password)"
    url="$(terraform -chdir=terraform-dev output -raw argocd_url)"
    host="${url#https://}"
    argocd login "$host" --grpc-web --insecure --username admin --password "$pass"
    echo "Waiting for platform-pocket-id"
    found=0
    for _ in $(seq 1 60); do
      if argocd app get platform-pocket-id >/dev/null 2>&1; then
        found=1
        break
      fi
      sleep 10
    done
    [[ "$found" == "1" ]] || { echo "platform-pocket-id was not created" >&2; exit 1; }
    argocd app wait platform-pocket-id --health --timeout 900
    terraform -chdir=terraform-dev apply -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars

# Delete Pocket ID clients while the API is up, destroy terraform-dev, then delete k3d.
[group('k3d')]
destroy:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{quote(justfile_directory())}}
    [[ -f terraform-dev/terraform.tfvars ]] || { echo "Missing terraform-dev/terraform.tfvars" >&2; exit 1; }
    eval "$(just k3d-env)"
    terraform -chdir=terraform-dev init -input=false
    terraform -chdir=terraform-dev apply -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
      -var=pocketid_oidc_enabled=false
    terraform -chdir=terraform-dev destroy -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
      -var=pocketid_oidc_enabled=false
    just k3d-down


