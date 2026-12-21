#!/usr/bin/env bash
set -euo pipefail
devpod version
eget --version
mise --version
terraform version
kubectl version --client
helm version
# Pin spot-checks (must match root mise.toml)
terraform version | grep -F '1.15.0'
kubectl version --client | grep -E 'v?1\.33\.3'
helm version | grep -F 'v3.19.1'
(cd /tmp && terraform version | grep -F '1.15.0')
echo "smoke ok"
