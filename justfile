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

[private]
check-gh-version version=(gh_version):
    {{ assert(semver_matches(version, gh_min_version) == "true", "failed: gh " + version + " does not satisfy " + gh_min_version + ". Update GitHub CLI in devbox.json (for example, set gh@latest), then run devbox update.") }}

[group('dotenv')]
decrypt-dotenv-file:
  @sops decrypt --input-type dotenv --output-type dotenv .env.enc > .env

[group('dotenv')]
encrypt-dotenv-file:
  @sops encrypt --input-type dotenv --output-type dotenv .env > .env.enc
