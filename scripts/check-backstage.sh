#!/usr/bin/env bash
# Offline ADR-018 rollout guards. No secrets, no cluster. Needs yq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
features=argocd/config/features.yaml
values=argocd/apps/backstage/values.yaml
app_secret=argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml
role_secret=argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml

# Per-profile merge (base, then that overlay's name+enabled if present).
# True if any profile's effective value is true. Order of overlay files
# must not matter. Schema lives in scripts/check-features-overlays.sh.
enabled() {
  local name="$1"
  local base ov overlay
  local any_profile=0
  base=$(yq -r ".[] | select(.name == \"$name\") | .enabled" "$features")
  base=${base:-false}
  for overlay in argocd/config/features.*.yaml; do
    [[ -f "$overlay" ]] || continue
    any_profile=1
    ov=$(yq -r ".[] | select(.name == \"$name\") | .enabled" "$overlay")
    if [[ -n "$ov" && "$ov" != "null" ]]; then
      [[ "$ov" == "true" ]] && return 0
    else
      [[ "$base" == "true" ]] && return 0
    fi
  done
  [[ "$any_profile" -eq 0 && "$base" == "true" ]]
}

# Every SopsSecret value is encrypted.
for f in argocd/apps/backstage/secrets/*.enc.yaml argocd/backstage/*.enc.yaml; do
  [[ -f "$f" ]] || continue
  if yq -r '.spec.secretTemplates[].stringData[]' "$f" | grep -v '^ENC\[AES256_GCM' | grep -q .; then
    echo "$f has a plaintext value" >&2
    exit 1
  fi
done

# Decision 4 / 1a: the CNPG role and its SopsSecret exist together or not at all.
# This repository ships the *.yaml.example template; the encrypted file is a
# consumer artifact rendered by `just secrets-init` (ADR-034).
role=$(yq -r '[.cluster.cluster.roles[] | select(.name == "backstage")] | length' argocd/platform/cnpg-cluster/values.yaml)
if [[ "$role" == "1" ]]; then
  if [[ ! -f "$role_secret" && ! -f "${role_secret%.enc.yaml}.yaml.example" ]]; then
    echo "CNPG role backstage without $role_secret (or its template)" >&2
    exit 1
  fi
  enabled app-backstage-db-role || { echo "CNPG role backstage without enabled app-backstage-db-role" >&2; exit 1; }
  yq -e '.cluster.cluster.roles[] | select(.name == "backstage" and .createdb == true and .connectionLimit == 40)' argocd/platform/cnpg-cluster/values.yaml >/dev/null
elif [[ -f "$role_secret" ]]; then
  echo "$role_secret without CNPG role backstage" >&2
  exit 1
fi

# GITHUB_TOKEN comes only from TF Secret backstage-github (ADR-018 §5); a
# second copy in the SopsSecret would shadow or be shadowed via envFrom.
if yq -e '.spec.secretTemplates[].stringData | has("GITHUB_TOKEN")' "$app_secret" >/dev/null 2>&1; then
  echo "GITHUB_TOKEN must not be in $app_secret (TF Secret backstage-github owns it)" >&2
  exit 1
fi
yq -e '.backstage.extraEnvVarsSecrets[] | select(. == "backstage-github")' "$values" >/dev/null

# Enabled app: role present and a real image tag.
if enabled app-backstage; then
  [[ "$role" == "1" ]] || { echo "app-backstage enabled without CNPG role backstage" >&2; exit 1; }
  [[ "$(yq -r '.[] | select(.name == "app-backstage") | .secretsPath' "$features")" == "argocd/apps/backstage/secrets" ]] || { echo "app-backstage enabled without secretsPath argocd/apps/backstage/secrets" >&2; exit 1; }
  tag=$(yq -r '.backstage.image.tag' "$values")
  [[ "$tag" =~ ^sha-[0-9a-f]{7}$ ]] || { echo "app-backstage enabled with image tag '$tag'" >&2; exit 1; }
  digest=$(yq -r '.backstage.image.digest' "$values")
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "app-backstage enabled with image digest '$digest'" >&2; exit 1; }
fi

# App POSTGRES_PASSWORD must equal the CNPG role password (spec §4.6). Needs
# sops + age key; CI without a key skips. Mismatch → auth failed in the pod.
if [[ -f "$role_secret" ]] && command -v sops >/dev/null; then
  if app_pw=$(sops -d --extract '["spec"]["secretTemplates"][0]["stringData"]["POSTGRES_PASSWORD"]' "$app_secret" 2>/dev/null) &&
    role_pw=$(sops -d --extract '["spec"]["secretTemplates"][0]["stringData"]["password"]' "$role_secret" 2>/dev/null); then
    if [[ "$app_pw" != "$role_pw" ]]; then
      echo "POSTGRES_PASSWORD in $app_secret != password in $role_secret" >&2
      exit 1
    fi
    # POSTGRES_URL (the key the app now reads) embeds the same password, URL-encoded.
    if app_url=$(sops -d --extract '["spec"]["secretTemplates"][0]["stringData"]["POSTGRES_URL"]' "$app_secret" 2>/dev/null); then
      url_pw=$(printf '%s' "$app_url" | python3 -I -c 'import sys,re,urllib.parse; m=re.match(r"^postgresql://backstage:([^@]*)@", sys.stdin.read()); print(urllib.parse.unquote(m.group(1)) if m else "")')
      if [[ "$url_pw" != "$role_pw" ]]; then
        echo "POSTGRES_URL in $app_secret does not embed the password in $role_secret" >&2
        exit 1
      fi
    else
      echo "POSTGRES_URL missing from $app_secret" >&2
      exit 1
    fi
  elif enabled app-backstage; then
    echo "note: could not decrypt to verify POSTGRES_PASSWORD match (age key?)" >&2
  fi
fi

# Service name the TF Ingress points at; image pull policy for k3d import.
yq -e '.fullnameOverride == "backstage"' "$values" >/dev/null
yq -e '.backstage.image.pullPolicy == "IfNotPresent"' "$values" >/dev/null
grep -Eq 'backstage_service[[:space:]]+=[[:space:]]+"backstage"' terraform/backstage.tf

# ADR-021 / ADR-022 plugins are compiled into the image (createApp does not
# auto-discover packages; the backend add is explicit too).
grep -Fq "plugin-kubernetes/alpha" backstage/packages/app/src/App.tsx \
  || { echo "App.tsx missing @backstage/plugin-kubernetes/alpha" >&2; exit 1; }
grep -Fq "plugin-kubernetes-backend" backstage/packages/backend/src/index.ts \
  || { echo "backend index missing plugin-kubernetes-backend" >&2; exit 1; }
grep -Fq "@backstage-community/plugin-argocd" backstage/packages/app/src/App.tsx \
  || { echo "App.tsx missing @backstage-community/plugin-argocd" >&2; exit 1; }
grep -Fq "plugin-argocd-backend" backstage/packages/backend/src/index.ts \
  || { echo "backend index missing plugin-argocd-backend" >&2; exit 1; }
grep -Fq "@internal/plugin-coder-workspaces" backstage/packages/app/src/App.tsx \
  || { echo "App.tsx missing @internal/plugin-coder-workspaces" >&2; exit 1; }
grep -Fq "plugin-coder-workspaces-backend" backstage/packages/backend/src/index.ts \
  || { echo "backend index missing plugin-coder-workspaces-backend" >&2; exit 1; }
grep -Fq 'COPY plugins plugins' backstage/Dockerfile \
  || { echo "Dockerfile missing COPY plugins plugins (ADR-024 F12)" >&2; exit 1; }

# Reloader opt-in on Deployment metadata (ADR-015 / ADR-021 / ADR-022). Chart
# key is backstage.annotations, not podAnnotations.
yq -e '.backstage.annotations["configmap.reloader.stakater.com/reload"] == "backstage-kubernetes,backstage-argocd,backstage-coder"' "$values" >/dev/null
yq -e '.backstage.annotations["secret.reloader.stakater.com/reload"] == "backstage-env,backstage-clusters,backstage-github,backstage-oidc,backstage-argocd,backstage-coder,backstage-private-catalog"' "$values" >/dev/null
yq -e '.backstage.extraAppConfig[] | select(.configMapRef == "backstage-kubernetes")' "$values" >/dev/null
yq -e '.backstage.extraAppConfig[] | select(.configMapRef == "backstage-argocd")' "$values" >/dev/null
yq -e '.backstage.extraAppConfig[] | select(.configMapRef == "backstage-coder")' "$values" >/dev/null
yq -e '.backstage.extraEnvVars[] | select(.name == "ARGOCD_AUTH_TOKEN") | .valueFrom.secretKeyRef.optional == true' "$values" >/dev/null
yq -e '.backstage.extraEnvVars[] | select(.name == "CODER_SESSION_TOKEN") | .valueFrom.secretKeyRef.optional == true' "$values" >/dev/null
yq -e '.backstage.extraVolumes[] | select(.name == "backstage-clusters") | .secret.optional == true' "$values" >/dev/null
# Users come only from the consumer-owned Secret (no personal data in git).
yq -e '.backstage.extraVolumes[] | select(.name == "backstage-private-catalog") | .secret.optional == true' "$values" >/dev/null
yq -e '.backstage.appConfig.catalog.locations[] | select(.type == "file" and .target == "/var/run/secrets/backstage-private-catalog/users.yaml") | (.rules[0].allow | join(",")) == "User"' "$values" >/dev/null
# User stays allowed on the url location (a disallowed kind fails the whole
# location while master still has a User); this file is guarded below instead.
yq -e '.backstage.appConfig.catalog.locations[] | select(.type == "url") | (.rules[0].allow | join(",")) == "Component,User"' "$values" >/dev/null
# Stale copies of moved entities must not win the location-key conflict.
yq -e '.backstage.appConfig.catalog.orphanStrategy == "delete"' "$values" >/dev/null
if yq -e 'select(.kind == "User")' catalog-info.yaml >/dev/null 2>&1; then
  echo "catalog-info.yaml must not define User entities (consumer Secret owns them)" >&2
  exit 1
fi
grep -Fq '"accounts.backstage"' terraform/argocd.tf \
  || { echo "terraform/argocd.tf missing accounts.backstage" >&2; exit 1; }
grep -Fq 'p, role:backstage, applications, get, */*, allow' terraform/argocd.tf \
  || { echo "terraform/argocd.tf missing role:backstage applications get" >&2; exit 1; }
grep -Fq 'g, backstage, role:backstage' terraform/argocd.tf \
  || { echo "terraform/argocd.tf missing g, backstage, role:backstage" >&2; exit 1; }
grep -E 'g, backstage, role:readonly' terraform/argocd.tf \
  && { echo "backstage must not use role:readonly (ADR-022 role:backstage)" >&2; exit 1; }
grep -Fq 'argocd_account_token' terraform/backstage.tf \
  || { echo "terraform/backstage.tf missing argocd_account_token" >&2; exit 1; }
grep -Fq 'backstage_argocd_token' terraform/variables.tf \
  && { echo "SOPS tfvar backstage_argocd_token must not exist (ADR-022: TF mints the JWT)" >&2; exit 1; }
grep -Fq 'backstage_coder_token' terraform/variables.tf \
  || { echo "terraform/variables.tf missing backstage_coder_token (ADR-024)" >&2; exit 1; }
grep -Fq 'prevent_destroy' terraform/backstage.tf \
  && { echo "terraform/backstage.tf must not use prevent_destroy" >&2; exit 1; }

echo "ok"
