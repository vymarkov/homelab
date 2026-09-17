justfile_min_version := "1.40.0"

# hello username:
#     @echo "Hello, ${username}"

gh := require("gh")
yq := require("yq")
docker := require("docker")
bash := require("bash")

gh_min_version := "^2.90.0"
gh_version := shell("gh version | awk 'NR==1 {print $3}'")

check-gh-version version=(gh_version):
    {{ assert(semver_matches(version, gh_min_version) == "true", "failed: gh " + version + " does not satisfy " + gh_min_version + ". Update GitHub CLI in devbox.json (for example, set gh@latest), then run devbox update.") }}

default: check-gh-version
    @echo 'Hello, world!'

# Local Talos cluster for terraform-dev (see docs/talos-dev-cluster.md)
talos-up:
    ./scripts/talos_cluster.sh up

talos-down:
    ./scripts/talos_cluster.sh down

talos-status:
    ./scripts/talos_cluster.sh status

talos-env:
    ./scripts/talos_cluster.sh env


