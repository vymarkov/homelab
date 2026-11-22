#!/usr/bin/env bash
# Guards the SopsSecret templates (ADR-034 phase 3, spec 2026-11-22-secrets-init-design.md):
#  - templates are argocd/**/*.yaml.example (a *.example.yaml would be applied by Argo)
#  - each is a parseable SopsSecret whose stringData values are "", a literal
#    `username`, or contain a placeholder from the closed grammar:
#      @GEN:password:<id>  @GEN:secret:<id>  @USER:<NAME>
# Usage: check-secret-templates.sh [ROOT]   (default: repo root)
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"
fail=0
violation() { echo "check-secret-templates: $1: $2" >&2; fail=1; }

shopt -s nullglob globstar
for f in argocd/**/*.example.yaml; do
  violation "$f" "name it *.yaml.example (Argo applies every *.yaml)"
done

for f in argocd/**/*.yaml.example; do
  # Parse first: a YAML error must fail the guard, not pass silently.
  if ! json=$(yq -o=json '.' "$f" 2>&1); then
    violation "$f" "not parseable YAML: ${json%%$'\n'*}"
    continue
  fi
  problems=$(printf '%s' "$json" | python3 -I -c '
import json, re, sys
doc = json.load(sys.stdin)
if not isinstance(doc, dict) or doc.get("kind") != "SopsSecret":
    print("kind is not SopsSecret")
    sys.exit(0)
GEN = re.compile(r"@GEN:([^:@/?&\s]*):([^:@/?&\s]*)")
USER = re.compile(r"@USER:([^:@/?&\s]*)")
for tpl in (doc.get("spec") or {}).get("secretTemplates") or []:
    for key, val in ((tpl or {}).get("stringData") or {}).items():
        val = "" if val is None else str(val)
        bad = False
        for kind, ident in GEN.findall(val):
            if kind not in ("password", "secret") or not re.fullmatch(r"[a-z0-9-]+", ident):
                print(f"{key}: unknown placeholder @GEN:{kind}:{ident}"); bad = True
        for name in USER.findall(val):
            if not re.fullmatch(r"[A-Z][A-Z0-9_]*", name):
                print(f"{key}: unknown placeholder @USER:{name}"); bad = True
        if bad or val == "" or key == "username" or GEN.search(val) or USER.search(val):
            continue
        print(f"{key}: literal value (use a placeholder)")
')
  while IFS= read -r line; do
    [[ -n $line ]] && violation "$f" "$line"
  done <<<"$problems"
done

exit "$fail"
