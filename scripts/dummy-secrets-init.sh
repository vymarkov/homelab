#!/usr/bin/env bash
# Renders dummy SopsSecrets for examples/complete (ADR-034 exception).
# Age key: examples/complete/secrets/age.key (gitignored; created if missing).
# Never overwrites an existing *.enc.yaml. Prints file names and counts, never values.
set -euo pipefail

die() { echo "dummy-secrets-init: $*" >&2; exit 1; }

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
dest=$root/examples/complete/secrets
key=$dest/age.key

for tool in sops age-keygen openssl gomplate; do
  command -v "$tool" >/dev/null || die "$tool not found (run through mise exec -- or an activated mise shell)"
done

mkdir -p "$dest"
chmod 700 "$dest"
if [[ ! -f $key ]]; then
  umask 077
  age-keygen -o "$key" >/dev/null 2>&1
  echo "dummy-secrets-init: created $key"
fi
chmod 600 "$key"
recipient=$(age-keygen -y "$key") || die "could not derive a recipient from $key"

printf 'creation_rules:\n  - path_regex: examples/complete/secrets/.+\\.enc\\.yaml$\n    age: %s\n    encrypted_regex: "^(data|stringData)$"\n' "$recipient" >"$dest/.sops.yaml"

SECRETS_SEED=$(openssl rand -hex 32)
export SECRETS_SEED

tmp=$(mktemp -d)
chmod 700 "$tmp"
trap 'rm -rf "$tmp"' EXIT
: >"$tmp/no-rules.yaml"

created=0
skipped=0
shopt -s nullglob globstar
templates=("$root"/argocd/**/*.yaml.example "$dest"/*.yaml.example)
existing=("$dest"/*.enc.yaml)
missing=0
for tpl in "${templates[@]}"; do
  target=$dest/$(basename "${tpl%.yaml.example}.enc.yaml")
  [[ -e $target ]] || missing=$((missing + 1))
done
if [[ ${#existing[@]} -gt 0 && $missing -gt 0 ]]; then
  die "refusing to create $missing missing file(s) beside existing dummy secrets; restore them or delete every $dest/*.enc.yaml and re-run"
fi
for tpl in "${templates[@]}"; do
  target=$dest/$(basename "${tpl%.yaml.example}.enc.yaml")
  if [[ -e $target ]]; then
    echo "skip    $target (exists)"
    skipped=$((skipped + 1))
    continue
  fi
  gomplate -t "lib=$here/secrets-init.lib.tmpl" -f "$tpl" >"$tmp/plain.yaml" || die "gomplate failed for $tpl"
  sops --config "$tmp/no-rules.yaml" -e --age "$recipient" --encrypted-regex '^(data|stringData)$' "$tmp/plain.yaml" >"$tmp/out.yaml" ||
    die "sops failed for $tpl"
  mv "$tmp/out.yaml" "$target"
  rm -f "$tmp/plain.yaml"
  echo "created $target"
  created=$((created + 1))
done
echo "dummy-secrets-init: created $created, skipped $skipped"
