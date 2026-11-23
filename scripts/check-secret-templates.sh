#!/usr/bin/env bash
# Guards the SopsSecret templates (ADR-034 phase 3, spec 2026-11-22-secrets-init-design.md):
#  - templates are argocd/**/*.yaml.example (a *.example.yaml would be applied by Argo)
#  - each renders with gomplate (so an unknown helper or a syntax error fails here) into a
#    parseable SopsSecret
#  - no stringData value is a literal: rendered with two different seeds, every value except
#    `username` must be empty or change (a generated value changes, a hard-coded one does not)
# Usage: check-secret-templates.sh [ROOT]   (default: repo root)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=${1:-$(dirname "$here")}
cd "$root"
fail=0
violation() { echo "check-secret-templates: $1: $2" >&2; fail=1; }

# Overrides from the caller's environment must not leak into the render.
render() { # render <seed> <template>
  env -i PATH="$PATH" HOME="${HOME:-/}" SECRETS_SEED="$1" gomplate -t "lib=$here/secrets-init.lib.tmpl" -f "$2" 2>&1
}

shopt -s nullglob globstar
for f in argocd/**/*.example.yaml; do
  violation "$f" "name it *.yaml.example (Argo applies every *.yaml)"
done

for f in argocd/**/*.yaml.example; do
  if ! a=$(render seed-a "$f"); then violation "$f" "gomplate failed: ${a##*err\":\"}"; continue; fi
  b=$(render seed-b "$f")
  # Parse first: a YAML error must fail the guard, not pass silently.
  if ! ja=$(yq -o=json '.' <<<"$a" 2>&1); then
    violation "$f" "not parseable YAML after rendering: ${ja%%$'\n'*}"
    continue
  fi
  jb=$(yq -o=json '.' <<<"$b")
  problems=$(python3 -I -c '
import json, sys
a, b = (json.loads(s) for s in sys.argv[1:3])
if not isinstance(a, dict) or a.get("kind") != "SopsSecret":
    print("kind is not SopsSecret")
    sys.exit(0)
def values(doc):
    for i, tpl in enumerate((doc.get("spec") or {}).get("secretTemplates") or []):
        for key, val in ((tpl or {}).get("stringData") or {}).items():
            yield (i, key), "" if val is None else str(val)
other = dict(values(b))
for k, val in values(a):
    if k[1] != "username" and val != "" and other.get(k) == val:
        print(f"{k[1]}: literal value (use a helper from scripts/secrets-init.lib.tmpl)")
' "$ja" "$jb")
  while IFS= read -r line; do
    [[ -n $line ]] && violation "$f" "$line"
  done <<<"$problems"
done

exit "$fail"
