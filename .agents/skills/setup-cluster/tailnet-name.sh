#!/usr/bin/env bash
# Prints the tailnet network name: the first label of this machine's MagicDNS
# suffix (`tail1234` for `tail1234.ts.net`). The secrets file stores it. Exits 1
# with no output when the machine has no MagicDNS suffix (logged out, MagicDNS off).
set -euo pipefail
tailscale status --json | mise exec -- yq -p json -e '.MagicDNSSuffix | split(".") | .[0] | select(length > 0)'
