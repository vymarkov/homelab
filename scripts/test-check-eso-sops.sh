#!/usr/bin/env bash
# Fixture tests for scripts/check-eso-sops.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
checker="$root/scripts/check-eso-sops.sh"
fail() { echo "test-check-eso-sops: $*" >&2; exit 1; }

bash "$checker" >/dev/null || fail "live tree must pass"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -a "$root/." "$tmp/repo"
# Drop the placeholder so the checker fails.
sed -i 's#https://example.invalid/secrets.git#https://example.invalid/other.git#' \
  "$tmp/repo/argocd/bootstrap/eso-sops/clustergitrepository.yaml"
if bash "$tmp/repo/scripts/check-eso-sops.sh" >/dev/null 2>&1; then
  fail "checker must fail when the placeholder URL changes"
fi

echo "test-check-eso-sops: ok"
