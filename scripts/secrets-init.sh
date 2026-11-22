#!/usr/bin/env bash
# Renders argocd/**/*.yaml.example SopsSecret templates into encrypted *.enc.yaml
# with the user's own age key (ADR-034 phase 3, spec 2026-11-22-secrets-init-design.md).
#   Recipient : $AGE_RECIPIENT, else derived from ~/.config/sops/age/keys.txt
#   Never overwrites an existing *.enc.yaml (a new password would no longer match
#   the live CNPG role, ADR-005). Prints file names and counts, never values.
#   Placeholders: @GEN:password:<id> (hex, 24 bytes, shared per id)
#                 @GEN:secret:hex-<name> (hex, 32 bytes) | @GEN:secret:<id> (base64, 32 bytes)
#                 @USER:<NAME> (value of env $NAME, else empty)
#   Per-app database override (written verbatim): ATUIN_DATABASE_URI, POCKETID_DATABASE_URI,
#   CODER_DATABASE_URI, BACKSTAGE_DATABASE_URI, ONETIMESECRET_DATABASE_URI,
#   ONETIMESECRET_DATABASE_URI_MIGRATIONS (defaults to ONETIMESECRET_DATABASE_URI).
# Usage: secrets-init.sh [ROOT]   (default: repo root)
set -euo pipefail

die() { echo "secrets-init: $*" >&2; exit 1; }

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"

for tool in sops age-keygen openssl; do
  command -v "$tool" >/dev/null || die "$tool not found (run inside devbox shell)"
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

declare -A values   # "<kind>:<id>" -> generated value, one per run
gen() { # gen <kind> <id> -> sets $genval (no subshell: the cache must persist)
  local k="$1:$2"
  if [[ -z ${values[$k]:-} ]]; then
    case "$1:$2" in
      password:*)   values[$k]=$(openssl rand -hex 24) ;;
      secret:hex-*) values[$k]=$(openssl rand -hex 32) ;;
      secret:*)     values[$k]=$(openssl rand -base64 32) ;;
    esac
  fi
  genval=${values[$k]}
}

# template key -> env var holding a full-URI override
declare -A override_env=(
  [ATUIN_DB_URI]=ATUIN_DATABASE_URI
  [DB_CONNECTION_STRING]=POCKETID_DATABASE_URI
  [url]=CODER_DATABASE_URI
  [POSTGRES_URL]=BACKSTAGE_DATABASE_URI
  [AUTH_DATABASE_URL]=ONETIMESECRET_DATABASE_URI
  [AUTH_DATABASE_URL_MIGRATIONS]=ONETIMESECRET_DATABASE_URI_MIGRATIONS
)

render() { # render <template> -> stdout
  local line key var v name rest out re='@(GEN:password|GEN:secret|USER):([A-Za-z0-9_-]+)'
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^[[:space:]]*# ]] && continue   # template comments (they name the grammar) are not output
    if [[ $line =~ ^([[:space:]]+)([A-Za-z0-9_.-]+):[[:space:]] ]]; then
      key=${BASH_REMATCH[2]}
      var=${override_env[$key]:-}
      if [[ -n $var ]]; then
        v=${!var:-}
        [[ -z $v && $var == ONETIMESECRET_DATABASE_URI_MIGRATIONS ]] && v=${ONETIMESECRET_DATABASE_URI:-}
        if [[ -n $v ]]; then
          printf "%s%s: '%s'\n" "${BASH_REMATCH[1]}" "$key" "${v//\'/\'\'}"
          continue
        fi
      fi
    fi
    out=""; rest=$line
    while [[ $rest =~ $re ]]; do
      out+=${rest%%"${BASH_REMATCH[0]}"*}
      case ${BASH_REMATCH[1]} in
        GEN:password) gen password "${BASH_REMATCH[2]}"; out+=$genval ;;
        GEN:secret)   gen secret "${BASH_REMATCH[2]}"; out+=$genval ;;
        USER)         name=${BASH_REMATCH[2]}; v=${!name:-}; out+=${v//\'/\'\'} ;;
      esac
      rest=${rest#*"${BASH_REMATCH[0]}"}
    done
    printf '%s\n' "$out$rest"
  done <"$1"
}

tmp=$(mktemp -d); chmod 700 "$tmp"; trap 'rm -rf "$tmp"' EXIT
: >"$tmp/no-rules.yaml"   # explicit --age below must not be matched against the repo's .sops.yaml rules
created=0; skipped=0
shopt -s nullglob globstar
for tpl in argocd/**/*.yaml.example; do
  target=${tpl%.yaml.example}.enc.yaml
  if [[ -e $target ]]; then
    echo "skip    $target (exists)"; skipped=$((skipped+1)); continue
  fi
  render "$tpl" >"$tmp/plain.yaml"
  sops --config "$tmp/no-rules.yaml" -e --age "$recipient" --encrypted-regex '^(data|stringData)$' "$tmp/plain.yaml" >"$tmp/out.yaml" ||
    die "sops failed for $tpl"
  mv "$tmp/out.yaml" "$target"; rm -f "$tmp/plain.yaml"
  echo "created $target"; created=$((created+1))
done
echo "secrets-init: created $created, skipped $skipped"
