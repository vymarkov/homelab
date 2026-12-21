#!/usr/bin/env bash
# ADR-034 exception: examples/complete dummy SopsSecrets. Offline; no values printed.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
fail() { echo "check-dummy-secrets: $*" >&2; exit 1; }

dest=examples/complete/secrets
[[ -d $dest ]] || fail "missing $dest"
[[ -f $dest/.sops.yaml ]] || fail "missing $dest/.sops.yaml"
[[ -f $dest/sopssecret-homepage-mcp.yaml.example ]] || fail "missing homepage-mcp dummy template"

if git ls-files -- "$dest/age.key" | grep -q .; then
  fail "dummy age key must not be tracked"
fi

mapfile -t enc < <(printf '%s\n' "$dest"/*.enc.yaml | sort)
[[ ${#enc[@]} -eq 22 && -f ${enc[0]} ]] || fail "expected 22 dummy *.enc.yaml, got ${#enc[@]}"

for f in "${enc[@]}"; do
  grep -q '^kind: SopsSecret$' "$f" || fail "$f is not a SopsSecret"
  grep -q '^sops:' "$f" || fail "$f is missing SOPS metadata"
  grep -q 'ENC\[AES256_GCM' "$f" || fail "$f is not SOPS-encrypted"
  if grep -E '^[[:space:]]+(password|HOMEPAGE_AUTH_SECRET|HOMEPAGE_MCP_TOKEN|ATUIN_DB_URI|DB_CONNECTION_STRING|ENCRYPTION_KEY|url|DATABASE_URL|SECRET|AUTH_SECRET|LITELLM_MASTER_KEY|UI_PASSWORD|[A-Z_]*_API_KEY|ARGOCD_API_TOKEN): ([^E"]|"[^"])' "$f"; then
    fail "$f has a plaintext secret field"
  fi
done

if git ls-files -- 'argocd/**/*.enc.yaml' | grep -q .; then
  fail "argocd/ must not track *.enc.yaml"
fi

echo "check-dummy-secrets: ok"
