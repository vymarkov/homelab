#!/usr/bin/env bash
# Prints the tailnet network name: the first label of this machine's MagicDNS
# suffix (`tail1234` for `tail1234.ts.net`). Both secret-store paths store it.
set -euo pipefail
tailscale status --json | mise exec -- yq -p json '.MagicDNSSuffix | split(".") | .[0]'
