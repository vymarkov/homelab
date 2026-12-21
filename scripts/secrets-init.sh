#!/usr/bin/env bash
# Renders argocd/**/*.yaml.example SopsSecret templates into encrypted *.enc.yaml
# with the user's own age key (ADR-034 phase 3, spec 2026-11-22-secrets-init-design.md).
#   Recipient : $AGE_RECIPIENT, else derived from ~/.config/sops/age/keys.txt
#   Never overwrites an existing *.enc.yaml (a new password would no longer match
#   the live CNPG role, ADR-005). Prints file names and counts, never values.
#   Templates : gomplate (Go templates); helpers and syntax in scripts/secrets-init.lib.tmpl.
#   Values    : derived from one random per-run seed, so an id gives the same value in every file.
#   Per-app database override (written verbatim): ATUIN_DATABASE_URI, POCKETID_DATABASE_URI,
#   CODER_DATABASE_URI, BACKSTAGE_DATABASE_URI, ONETIMESECRET_DATABASE_URI,
#   ONETIMESECRET_DATABASE_URI_MIGRATIONS (defaults to ONETIMESECRET_DATABASE_URI), VAULTWARDEN_DATABASE_URI, FORGEJO_DATABASE_URI,
#   LITELLM_DATABASE_URI.
# Usage: secrets-init.sh [ROOT]   (default: repo root)
set -euo pipefail

die() { echo "secrets-init: $*" >&2; exit 1; }

here=$(cd "$(dirname "$0")" && pwd)
root=${1:-$(dirname "$here")}
cd "$root"

for tool in sops age-keygen openssl gomplate; do
  command -v "$tool" >/dev/null || die "$tool not found (run through mise exec -- or an activated mise shell)"
done

recipient=${AGE_RECIPIENT:-}
if [[ -z $recipient ]]; then
  keys=${HOME:-}/.config/sops/age/keys.txt
  [[ -f $keys ]] || die "no age recipient: set AGE_RECIPIENT or create $keys with 'age-keygen -o $keys'"
  recipient=$(age-keygen -y "$keys") || die "could not derive a recipient from $keys"
fi

# .sops.yaml only helps later `sops` edits; the recipient below always wins for encryption.
if [[ -f .sops.yaml ]]; then
  grep -qF "$recipient" .sops.yaml ||
    echo "secrets-init: warning: .sops.yaml does not name your recipient; later 'sops' edits will use that file's key. It was left unchanged." >&2
else
  printf 'creation_rules:\n  - path_regex: argocd/.+\\.enc\\.yaml$\n    age: %s\n    encrypted_regex: "^(data|stringData)$"\n' "$recipient" >.sops.yaml
fi

# Random per run, never stored: the templates derive every password/secret from it.
SECRETS_SEED=$(openssl rand -hex 32); export SECRETS_SEED

tmp=$(mktemp -d); chmod 700 "$tmp"; trap 'rm -rf "$tmp"' EXIT
: >"$tmp/no-rules.yaml"   # explicit --age below must not be matched against the repo's .sops.yaml rules
created=0; skipped=0
shopt -s nullglob globstar
for tpl in argocd/**/*.yaml.example; do
  target=${tpl%.yaml.example}.enc.yaml
  if [[ -e $target ]]; then
    echo "skip    $target (exists)"; skipped=$((skipped+1)); continue
  fi
  gomplate -t "lib=$here/secrets-init.lib.tmpl" -f "$tpl" >"$tmp/plain.yaml" || die "gomplate failed for $tpl"
  sops --config "$tmp/no-rules.yaml" -e --age "$recipient" --encrypted-regex '^(data|stringData)$' "$tmp/plain.yaml" >"$tmp/out.yaml" ||
    die "sops failed for $tpl"
  mv "$tmp/out.yaml" "$target"; rm -f "$tmp/plain.yaml"
  echo "created $target"; created=$((created+1))
done
echo "secrets-init: created $created, skipped $skipped"
