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

default_env_name := env("HOSTNAME")
devpod_workspace_id := if env("DEVPOD", "false") == "true" {
  env("DEVPOD_WORKSPACE_ID", default_env_name)
} else {
  default_env_name
}
environment := env("ENV", devpod_workspace_id)

# k3d cluster + examples/complete terraform (flat recipe names)
import 'examples/complete/justfile'

[private]
default:
    @just --list
    @just check-gh-version
    @echo ""
    @echo "Current working env: {{environment}}"

[private]
check-gh-version version=(gh_version):
    {{ assert(semver_matches(version, gh_min_version) == "true", "failed: gh " + version + " does not satisfy " + gh_min_version + ". Update GitHub CLI in devbox.json (for example, set gh@latest), then run devbox update.") }}

[group('dotenv')]
decrypt-dotenv-file:
  @sops decrypt --input-type dotenv --output-type dotenv .env.enc > .env

[group('dotenv')]
encrypt-dotenv-file:
  @sops encrypt --input-type dotenv --output-type dotenv .env > .env.enc

# ADR-019 shared-namespace guard (offline) and its self-test. Run before
# merging anything that touches platform-apps / platform-system: GitHub
# Actions does not run jobs on this account, so CI alone is not enough.
[group('checks')]
platform-namespaces-check:
    {{bash}} {{quote(justfile_directory() / "scripts/check-platform-namespaces-test.sh")}}
    {{bash}} {{quote(justfile_directory() / "scripts/check-platform-namespaces.sh")}}
