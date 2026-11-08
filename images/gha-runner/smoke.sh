#!/usr/bin/env bash
set -euo pipefail
devpod version
eget --version
devbox version
terraform version
kubectl version --client
helm version
# Pin spot-checks (must match root devbox.json)
terraform version | grep -F '1.15.0'
kubectl version --client | grep -E 'v?1\.33\.3'
helm version | grep -F 'v3.19.1'
echo "smoke ok"
