justfile_min_version := "1.40.0"

gh := require("gh")
yq := require("yq")
docker := require("docker")
bash := require("bash")

gh_min_version := "^2.90.0"
gh_version := shell("gh version | awk 'NR==1 {print $3}'")

import 'examples/complete/justfile'
import 'backstage/justfile'

[private]
default:
    @just --list
    @just check-gh-version
    @echo ""
    @echo "Current working env: {{environment}}"

# Render argocd/**/*.yaml.example SopsSecrets into encrypted *.enc.yaml with your own age key (never overwrites). See docs/sops-age-secrets.md.
secrets-init:
    {{ bash }} scripts/secrets-init.sh

# Render dummy SopsSecrets for examples/complete with a separate local age key (never overwrites).
dummy-secrets-init:
    {{ bash }} scripts/dummy-secrets-init.sh

[private]
check-gh-version version=(gh_version):
    {{ assert(semver_matches(version, gh_min_version) == "true", "failed: gh " + version + " does not satisfy " + gh_min_version + ". Update gh in mise.toml, then run mise install.") }}
