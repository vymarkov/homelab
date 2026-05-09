justfile_min_version := "1.40.0"

# hello username:
#     @echo "Hello, ${username}"

gh := require("gh")
yq := require("yq")
docker := require("docker")
bash := require("bash")

gh_min_version := "^2.90.0"
gh_version := shell("gh version | awk 'NR==1 {print $3}'")

check-gh-version:
    {{ assert(semver_matches(gh_version, gh_min_version) == "true", "failed: gh " + gh_version + " does not satisfy " + gh_min_version + ". Update GitHub CLI in devbox.json (for example, set gh@latest), then run devbox update.") }}

default: check-gh-version
    @echo 'Hello, world!'


