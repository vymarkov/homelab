# Homepage Dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve a Homepage dashboard that discovers only the Atuin, Pocket ID, and Coder Ingresses and signs users in through Pocket ID group `homepage-users`.

**Architecture:** The existing ApplicationSet `templatePatch` gains one `valuesObject` under its Helm branch, and only when `chart` is `app-template` and a `homepage` block is present. That block is set on `app-atuin` only. Pocket ID and Coder keep Terraform-owned Tailscale Ingresses; those two resources `merge()` a shared `local.homepage_annotations` map. Homepage itself is plain YAML under `argocd/apps/homepage/` (image `v2.4.0`, one replica). Terraform owns the namespace, Tailscale Ingress, public URL ConfigMap, and the Pocket ID client secret. `HOMEPAGE_AUTH_SECRET` is a SopsSecret in that same directory. `argocd appset generate` dials the Argo CD API, so the local test renders that same `templatePatch` string with Helm `tpl` (Sprig `hasKey`, `eq`, and `toJson`).

**Tech Stack:** ApplicationSet go-template (`missingkey=error`), Helm app-template values merge, Terraform `kubernetes_ingress_v1` + `trozz/pocketid`, Homepage `v2.4.0`, SOPS + age, devbox-pinned `helm`, `yq`, `terraform`, `sops`, `kubectl`.

## Global Constraints

- Commands assume a devbox shell (`DEVBOX_SHELL_ENABLED` set). If it is unset, prefix each command with `devbox run --`.
- Do not run `terraform -chdir=terraform` init against the Neon `pg` backend for these tests. Use `terraform -chdir=terraform init -backend=false`.
- Do not apply `terraform/` at the local k3d context. Do not commit `.env`, `terraform.tfvars`, or a plaintext SopsSecret.
- `homepage_enabled` defaults to `false` in `terraform/`, `terraform-dev/`, and `examples/disaster-recovery/`.
- No second `templatePatch`. Insert `valuesObject` only inside the existing Helm branch, immediately after `valueFiles`.
- Annotation path is hardcoded `ingress.main.annotations` (bjw-s app-template 4.6.2). Do not add `annotationsPath`. Also require `eq .chart "app-template"` so `platform-cnpg-operator`, `platform-cnpg-cluster-helm`, `app-linkding`, and `platform-coder` ignore a `homepage` block. `platform-pocket-id` is app-template too; do not give it a `homepage` block. Its chart ingress is off and the live Ingress is Terraform.
- ADR §1 already requires `podSelector` on the `homepage` block, and §3 requires `gethomepage.dev/href` and `gethomepage.dev/pod-selector` on every annotated Ingress. Required fields when the block is present: `name`, `group`, `icon`, `description`, `href`, `podSelector`. Pipe every template value through `toJson`. Never set `pod-selector` to `""` (Homepage treats a blank selector as every pod in the namespace). The ADR sample's `if` is only `hasKey`. This plan adds `eq .chart "app-template"` and updates that sample so the two stay the same.
- Ingress audit (do not re-open it): `kubernetes_ingress_v1` exists in `terraform/argocd.tf` (`argocd_tailscale`), `terraform/pocket-id.tf` (`pocket_id_tailscale`), `terraform/coder.tf` (`coder_tailscale`), and `terraform/atuin.tf` (`atuin_tailscale`, `count = var.atuin_enabled`, default `false`). `terraform/linkding.tf` has no Ingress. The live Atuin Ingress is the app-template chart (`argocd/apps/atuin/values.yaml`, host `atuin`). Annotate only `pocket_id_tailscale`, `coder_tailscale`, and the Atuin chart. Do not put `gethomepage.dev/*` on the Homepage Ingress (acceptance allows exactly three Ingresses).
- No `ignore_changes` on those Ingresses.
- Homepage image is `ghcr.io/gethomepage/homepage:v2.4.0` (latest stable release, 2026-09-17; includes `HOMEPAGE_OIDC_*` and callback id `homepage-oidc`), `imagePullPolicy: IfNotPresent`, `replicas: 1`. Namespace `homepage`. Application wave `"10"`.
- `kubernetes.yaml` is `mode: cluster` and `ingress: true`. Do not set `traefik` or `gateway`. v2.4.0 defaults ingress discovery on; set `ingress: true` anyway so the file matches ADR §3.
- ClusterRole verbs are `get` and `list` on core `namespaces`, `pods`, `nodes`; `extensions` and `networking.k8s.io` `ingresses`; `metrics.k8s.io` `nodes` and `pods`. No `traefik.io` rules. No `gateway.networking.k8s.io` rules. No static `kubernetes.io/service-account-token` Secret. The upstream k8s sample still has that Secret; this cluster is Kubernetes 1.33, and `automountServiceAccountToken: true` is the token Homepage reads. Drop the sample's `ServiceAccount.secrets` list as well.
- ApplicationSet directory sources do not set `directory.recurse`. A file under `argocd/apps/homepage/secrets/` is not synced. The SopsSecret is `argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml`, next to the Deployment. `.sops.yaml` already matches `argocd/.+\.enc\.yaml$`.
- `services.yaml`, `bookmarks.yaml`, and `widgets.yaml` are `[]`. Discovered tiles come from Ingress annotations. Do not invent a TrueNAS or router href. `terraform-truenas-immich/terraform.tfvars.example` uses `https://truenas.example.com`, and `.env` has no `TRUENAS_API_URL`. A real static link is a later one-line edit to `bookmarks.yaml`.
- No widget is configured. `widgets.yaml` is `[]`. The SopsSecret `stringData` key is `HOMEPAGE_AUTH_SECRET` only. Do not set `HOMEPAGE_OIDC_SCOPE` (v2.4.0 defaults to `openid email profile`). Do not set `HOMEPAGE_AUTH_PASSWORD`.
- OIDC callback is `{homepage_url}/api/auth/callback/homepage-oidc`. Group `homepage-users`. Client id `homepage`. `pkce_enabled = true` and `is_public = false`, same as `pocketid_client.coder`. Homepage v2.4.0's NextAuth provider sends PKCE (`checks` include `pkce`) and token auth `client_secret_basic`. Homepage does no claim filtering; `allowed_user_groups` is the only access check.
- `HOMEPAGE_ALLOWED_HOSTS` is a Deployment env `value`, not a ConfigMap value. Kubelet expands `$(MY_POD_IP)` only in container env. Set it to `$(HOMEPAGE_ALLOWED_HOST),$(MY_POD_IP):3000` with both source env vars declared earlier in the same container.
- Do not set `PUID` or `PGID`. The v2.4.0 image's files are owned by `1000:1000` and the entrypoint defaults `PUID=0`, then `su-exec`s only when the process started as root. `securityContext.runAsUser: 1000` and `runAsNonRoot: true` start node as that user and skip the chown.
- ApplicationSet `revision: HEAD` is the repo default branch. This feature branch does not sync. Pre-merge acceptance is `kubectl apply -f argocd/apps/homepage/` after Terraform has created the namespace, ConfigMap `homepage-public`, and Secret `homepage-oidc`. Do not merge the `enabled: "true"` commit until that apply has succeeded.
- Git href for Atuin is the prod MagicDNS name `https://atuin.tailc64409.ts.net` (`env=prod` has an empty `ts_suffix`; the chart host is already `atuin`). `features.yaml` is not per-env. Terraform hrefs use `local.ts_suffix` and `var.tailnet_network_name`, not a hardcoded tailnet.
- Pod selectors are the Helm release names, which are the Application names: `app.kubernetes.io/instance=app-atuin`, `app.kubernetes.io/instance=platform-pocket-id`, `app.kubernetes.io/instance=platform-coder`. Coder chart `coder.selectorLabels` and bjw-s app-template both set `app.kubernetes.io/instance` to `.Release.Name`. Argo CD's Helm release name defaults to the Application name.
- Day-2 secret: `HOMEPAGE_AUTH_SECRET` is a SopsSecret. The Pocket ID client secret is the ADR-005 / ADR-012 Terraform seed (`kubernetes_secret_v1.homepage_oidc`), not a value in Git.
- Icons are dashboard-icons filenames (`atuin.png`, `pocket-id.png`, `coder.png`). A missing icon file shows Homepage's fallback and does not drop the tile.

---

## File structure

- `scripts/check-homepage-appset.sh` renders `templatePatch` and asserts who receives `valuesObject`.
- `scripts/check-homepage-tf.sh` asserts which Ingress resources carry `local.homepage_annotations`, and that the URL / OIDC resources exist.
- `argocd/bootstrap/applicationset.yaml` inserts the Helm `valuesObject`.
- `argocd/config/features.yaml` holds the Atuin `homepage` block and the `app-homepage` toggle.
- `terraform/locals.tf` holds `local.homepage_annotations`.
- `terraform/pocket-id.tf` and `terraform/coder.tf` merge that map into the existing Ingress.
- `argocd/apps/homepage/*.yaml` is the Argo directory app (ServiceAccount, RBAC, ConfigMap, Deployment, Service, SopsSecret).
- `terraform/homepage.tf` owns namespace, ConfigMap `homepage-public`, and the Tailscale Ingress.
- `terraform/variables.tf`, `terraform-dev/variables.tf`, `terraform-dev/main.tf`, `examples/disaster-recovery/variables.tf`, `examples/disaster-recovery/main.tf` carry `homepage_enabled`.
- `terraform/pocketid-oidc.tf` owns group `homepage-users`, client `homepage`, and Secret `homepage-oidc`.
- `docs/oidc-pocket-id.md` lists that client next to Coder and Argo CD.
- `docs/decisions/ADR-013-homepage-dashboard.md` is updated so the sample matches the fields this plan implements.

### Task 1: ApplicationSet `valuesObject`

**Files:**
- Create: `scripts/check-homepage-appset.sh`
- Modify: `argocd/bootstrap/applicationset.yaml` (insert after the `valueFiles` entry, inside the Helm branch)
- Modify: `argocd/config/features.yaml` (`app-atuin` entry and the header comment)
- Modify: `docs/decisions/ADR-013-homepage-dashboard.md` (sample block, `valuesObject` sample, required-field sentence, static-link sentence, auth-secret sentence)
- Test: `scripts/check-homepage-appset.sh`

**Interfaces:**
- Consumes: ApplicationSet `spec.templatePatch` Helm branch (`sourceKind == "helm"`, `valueFiles` already present). `goTemplateOptions` already includes `missingkey=error`.
- Produces: optional map `homepage` with string fields `name`, `group`, `icon`, `description`, `href`, `podSelector`. When present on a Helm item whose `chart` is `app-template`, `spec.sources[0].helm.valuesObject` is:

```yaml
ingress:
  main:
    annotations:
      gethomepage.dev/enabled: "true"
      gethomepage.dev/name: <name>
      gethomepage.dev/group: <group>
      gethomepage.dev/icon: <icon>
      gethomepage.dev/description: <description>
      gethomepage.dev/href: <href>
      gethomepage.dev/pod-selector: <podSelector>
```

A Helm item without `homepage`, a Helm item whose chart is not `app-template`, and any directory item, has no `valuesObject`.

- [ ] **Step 1: Write the failing test**

Create `scripts/check-homepage-appset.sh`:

```bash
#!/usr/bin/env bash
# Renders argocd/bootstrap/applicationset.yaml templatePatch through Helm tpl.
# argocd appset generate talks to the Argo CD API; this stays offline.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
patch=$(yq -r '.spec.templatePatch' "$root/argocd/bootstrap/applicationset.yaml")

for field in name group icon description href podSelector; do
  if ! grep -q ".homepage.${field}" <<<"$patch"; then
    echo "templatePatch does not reference .homepage.${field}" >&2
    exit 1
  fi
done

if ! grep -q 'eq .chart "app-template"' <<<"$patch"; then
  echo "templatePatch does not limit valuesObject to app-template" >&2
  exit 1
fi

if ! grep -q 'toJson' <<<"$patch"; then
  echo "templatePatch does not pipe homepage values through toJson" >&2
  exit 1
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/chart/templates"

cat > "$tmpdir/chart/Chart.yaml" << 'EOF'
apiVersion: v2
name: appset-render
version: 0.0.0
EOF

cat > "$tmpdir/chart/templates/out.yaml" << 'EOF'
{{ tpl .Values.patch .Values.item }}
EOF

render() {
  local name="$1"
  local item="$2"
  {
    echo "patch: |"
    printf '%s\n' "$patch" | sed 's/^/  /'
    echo "item:"
    printf '%s\n' "$item" | sed 's/^/  /'
  } > "$tmpdir/chart/values.yaml"
  helm template appset "$tmpdir/chart" > "$tmpdir/${name}.yaml"
}

render plain "$(cat << 'EOF'
name: app-plain
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
EOF
)"

render home "$(cat << 'EOF'
name: app-home
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: app-template
chartVersion: "4.6.2"
valuesPath: argocd/apps/home
valueFile: values.yaml
homepage:
  name: Home
  group: Tools
  icon: home.png
  description: Demo
  href: https://home.example.ts.net
  podSelector: app.kubernetes.io/instance=app-home
EOF
)"

render linkding "$(cat << 'EOF'
name: app-linkding
autoSync: "false"
sourceKind: helm
chartRepo: https://charts.pascaliske.dev
chart: linkding
chartVersion: ""
valuesPath: argocd/apps/linkding
valueFile: values.yaml
homepage:
  name: Linkding
  group: Tools
  icon: linkding.png
  description: Should not render
  href: https://linkding.example.ts.net
  podSelector: app.kubernetes.io/instance=app-linkding
EOF
)"

render directory "$(cat << 'EOF'
name: app-dir
autoSync: "false"
sourceKind: directory
sourcePath: argocd/apps/dir
homepage:
  name: Dir
  group: Tools
  icon: dir.png
  description: Should not render
  href: https://dir.example.ts.net
  podSelector: app.kubernetes.io/instance=app-dir
EOF
)"

yq -e '.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/demo/values.yaml"' "$tmpdir/plain.yaml" >/dev/null
yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/plain.yaml" >/dev/null

# ADR: an entry without homepage is byte-identical to the patch with the if-block removed.
stripped=$(python3 -c '
import sys
p = sys.stdin.read()
start = p.find("{{- if and (eq .chart \"app-template\") (hasKey . \"homepage\") }}")
if start < 0:
    sys.stderr.write("homepage if-block missing\n")
    sys.exit(1)
end = p.find("{{- end }}", start)
if end < 0:
    sys.stderr.write("homepage if-block has no end\n")
    sys.exit(1)
end += len("{{- end }}\n")
sys.stdout.write(p[:start] + p[end:])
' <<<"$patch")
saved_patch=$patch
patch=$stripped
render plain-base "$(cat << 'EOF'
name: app-plain
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: demo
chartVersion: "1.0.0"
valuesPath: argocd/apps/demo
valueFile: values.yaml
EOF
)"
render home-base "$(cat << 'EOF'
name: app-home
autoSync: "false"
sourceKind: helm
chartRepo: https://example.com
chart: app-template
chartVersion: "4.6.2"
valuesPath: argocd/apps/home
valueFile: values.yaml
homepage:
  name: Home
  group: Tools
  icon: home.png
  description: Demo
  href: https://home.example.ts.net
  podSelector: app.kubernetes.io/instance=app-home
EOF
)"
patch=$saved_patch
diff -u "$tmpdir/plain-base.yaml" "$tmpdir/plain.yaml"
cp "$tmpdir/home.yaml" "$tmpdir/home-without.yaml"
yq -i 'del(.spec.sources[0].helm.valuesObject)' "$tmpdir/home-without.yaml"
diff -u "$tmpdir/home-base.yaml" "$tmpdir/home-without.yaml"

href=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/href"]' "$tmpdir/home.yaml")
selector=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/pod-selector"]' "$tmpdir/home.yaml")
enabled=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/enabled"]' "$tmpdir/home.yaml")
name=$(yq -e '.spec.sources[0].helm.valuesObject.ingress.main.annotations["gethomepage.dev/name"]' "$tmpdir/home.yaml")
test "$href" = "https://home.example.ts.net"
test "$selector" = "app.kubernetes.io/instance=app-home"
test "$enabled" = "true"
test "$name" = "Home"
yq -e '.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/home/values.yaml"' "$tmpdir/home.yaml" >/dev/null

yq -e '.spec.sources[0].helm | has("valuesObject") | not' "$tmpdir/linkding.yaml" >/dev/null
yq -e '.spec.sources[0].chart == "linkding"' "$tmpdir/linkding.yaml" >/dev/null

if grep -q valuesObject "$tmpdir/directory.yaml"; then
  echo "directory app leaked valuesObject" >&2
  exit 1
fi
yq -e '.spec.source.path == "argocd/apps/dir"' "$tmpdir/directory.yaml" >/dev/null

# Exactly one features.yaml entry carries the block, and it is Atuin.
names=$(yq -r '.[] | select(has("homepage")) | .name' "$root/argocd/config/features.yaml")
test "$names" = "app-atuin"
yq -e '.[] | select(.name == "app-atuin") | .homepage.podSelector == "app.kubernetes.io/instance=app-atuin"' "$root/argocd/config/features.yaml" >/dev/null
yq -e '.[] | select(.name == "app-atuin") | .homepage.href == "https://atuin.tailc64409.ts.net"' "$root/argocd/config/features.yaml" >/dev/null

echo "ok"
```

```bash
chmod +x scripts/check-homepage-appset.sh
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `./scripts/check-homepage-appset.sh`

Expected: exit non-zero, stderr contains `templatePatch does not reference .homepage.name`.

- [ ] **Step 3: Insert `valuesObject`, the Atuin block, and the ADR sample**

In `argocd/bootstrap/applicationset.yaml`, replace the Helm `valueFiles` list with:

```yaml
            valueFiles:
              - $values/{{ .valuesPath }}/{{ .valueFile }}
            {{- if and (eq .chart "app-template") (hasKey . "homepage") }}
            valuesObject:
              ingress:
                main:
                  annotations:
                    gethomepage.dev/enabled: "true"
                    gethomepage.dev/name: {{ .homepage.name | toJson }}
                    gethomepage.dev/group: {{ .homepage.group | toJson }}
                    gethomepage.dev/icon: {{ .homepage.icon | toJson }}
                    gethomepage.dev/description: {{ .homepage.description | toJson }}
                    gethomepage.dev/href: {{ .homepage.href | toJson }}
                    gethomepage.dev/pod-selector: {{ .homepage.podSelector | toJson }}
            {{- end }}
```

The `{{- if` stays inside the `eq .sourceKind "helm"` branch, directly after `valueFiles`. Do not add another `templatePatch` key.

On `app-atuin` in `argocd/config/features.yaml`, add this sibling of `wave`:

```yaml
  homepage:
    name: Atuin
    group: Tools
    icon: atuin.png
    description: Shell history sync
    href: https://atuin.tailc64409.ts.net
    podSelector: app.kubernetes.io/instance=app-atuin
```

In the header comment of `features.yaml`, after the `helm:` line, add:

```yaml
# optional homepage on chart app-template: name, group, icon, description, href, podSelector
#   -> ingress.main.annotations (ADR-013). Ignored on other charts and on directory apps.
```

In `docs/decisions/ADR-013-homepage-dashboard.md`, replace the sample `homepage` block with:

```yaml
- name: app-atuin
  enabled: "true"
  homepage:
    name: Atuin
    group: Tools
    icon: atuin.png
    description: Shell history sync
    href: https://atuin.<tailnet>.ts.net
    podSelector: app.kubernetes.io/instance=app-atuin
```

Replace the `valuesObject` sample with:

```yaml
# inside the existing templatePatch, Helm source item
          helm:
            valueFiles:
              - ...                      # unchanged
  {{- if and (eq .chart "app-template") (hasKey . "homepage") }}
            valuesObject:
              ingress:
                main:
                  annotations:
                    gethomepage.dev/enabled: "true"
                    gethomepage.dev/name: {{ .homepage.name | toJson }}
                    gethomepage.dev/group: {{ .homepage.group | toJson }}
                    gethomepage.dev/icon: {{ .homepage.icon | toJson }}
                    gethomepage.dev/description: {{ .homepage.description | toJson }}
                    gethomepage.dev/href: {{ .homepage.href | toJson }}
                    gethomepage.dev/pod-selector: {{ .homepage.podSelector | toJson }}
  {{- end }}
```

Replace the required-field sentence with:

```markdown
The application path is hardcoded for the app-template chart (`ingress.main.annotations`). All `homepage.*` fields (`name`, `group`, `icon`, `description`, `href`, `podSelector`) are **required** when the block is present. `podSelector` is the `gethomepage.dev/pod-selector` annotation from §3. Each value is piped through `toJson`. The `if` also requires `chart == app-template`, so a `homepage` block on any other chart renders nothing. Implementation verifies with a local render of `templatePatch` (Helm `tpl`; `argocd appset generate` needs the Argo CD API) that entries without `homepage` render byte-identical to today and `app-atuin` gains only `valuesObject`.
```

Replace the static-link sentence in §4 with:

```markdown
- `services.yaml`, `bookmarks.yaml`, and `widgets.yaml` are empty lists. This repo has no committed TrueNAS UI URL or router URL; do not invent one. A later edit can add a bookmark when a real href exists.
```

Replace the auth-secret sentence in §5 with:

```markdown
- `HOMEPAGE_AUTH_SECRET` (≥32 chars) in a SopsSecret. No widget is configured, so the secret has no widget API keys.
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `./scripts/check-homepage-appset.sh`

Expected: prints `ok` and exits 0.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-homepage-appset.sh argocd/bootstrap/applicationset.yaml argocd/config/features.yaml docs/decisions/ADR-013-homepage-dashboard.md
git commit -m "$(cat << 'EOF'
feat: inject Homepage annotations for app-template Ingresses

Atuin is the only Helm Ingress on app-template, so the existing ApplicationSet patch writes a fixed valuesObject when that chart has a homepage block.

EOF
)"
```

### Task 2: Terraform Ingress annotations

**Files:**
- Create: `scripts/check-homepage-tf.sh`
- Modify: `terraform/locals.tf`
- Modify: `terraform/pocket-id.tf` (annotations on `kubernetes_ingress_v1.pocket_id_tailscale`)
- Modify: `terraform/coder.tf` (annotations on `kubernetes_ingress_v1.coder_tailscale`)
- Test: `scripts/check-homepage-tf.sh`

**Interfaces:**
- Consumes: `local.tailscale_ingress_annotations`, `local.ts_suffix`, `var.tailnet_network_name`.
- Produces: `local.homepage_annotations["pocket-id"]` and `local.homepage_annotations["coder"]`. Each value is a map of string annotation keys `gethomepage.dev/enabled`, `name`, `group`, `icon`, `description`, `href`, `pod-selector`. Href is `https://<host>${ts_suffix}.<tailnet>.ts.net` with host `pocket-id` or `coder`.

- [ ] **Step 1: Write the failing test**

Create `scripts/check-homepage-tf.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

grep -q 'homepage_annotations\["pocket-id"\]' terraform/pocket-id.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["pocket-id"\])' terraform/pocket-id.tf
grep -q 'homepage_annotations\["coder"\]' terraform/coder.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["coder"\])' terraform/coder.tf
grep -q 'gethomepage.dev/pod-selector' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=platform-pocket-id' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=platform-coder' terraform/locals.tf
grep -q 'pocket-id\${local.ts_suffix}' terraform/locals.tf
grep -q 'coder\${local.ts_suffix}' terraform/locals.tf

if grep -n 'ignore_changes' terraform/pocket-id.tf terraform/coder.tf; then
  echo "Ingress resources must not ignore annotation drift" >&2
  exit 1
fi

if grep -n 'gethomepage.dev' terraform/argocd.tf terraform/atuin.tf terraform/linkding.tf; then
  echo "homepage annotations leaked onto an Ingress this ADR does not list" >&2
  exit 1
fi

echo "ok"
```

```bash
chmod +x scripts/check-homepage-tf.sh
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `./scripts/check-homepage-tf.sh`

Expected: exit 1 from `grep` because `homepage_annotations` is absent.

- [ ] **Step 3: Add the map and merge it**

Append to the `locals` block in `terraform/locals.tf`:

```hcl
  # ADR-013. Keys are the Tailscale Ingress names. Atuin is not here:
  # atuin_enabled stays false and the live Ingress is the app-template chart.
  homepage_annotations = {
    pocket-id = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Pocket ID"
      "gethomepage.dev/group"        = "Identity"
      "gethomepage.dev/icon"         = "pocket-id.png"
      "gethomepage.dev/description"  = "Lab identity provider"
      "gethomepage.dev/href"         = "https://pocket-id${local.ts_suffix}.${var.tailnet_network_name}.ts.net"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=platform-pocket-id"
    }
    coder = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Coder"
      "gethomepage.dev/group"        = "Development"
      "gethomepage.dev/icon"         = "coder.png"
      "gethomepage.dev/description"  = "Dev environments"
      "gethomepage.dev/href"         = "https://coder${local.ts_suffix}.${var.tailnet_network_name}.ts.net"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=platform-coder"
    }
  }
```

In `terraform/pocket-id.tf`, set the Ingress annotations to:

```hcl
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["pocket-id"])
```

In `terraform/coder.tf`, set the Ingress annotations to:

```hcl
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["coder"])
```

Do not add `lifecycle { ignore_changes = ... }`. Do not edit `argocd.tf`, `atuin.tf`, or `linkding.tf`.

- [ ] **Step 4: Run the test to verify it passes**

Run: `terraform -chdir=terraform fmt && ./scripts/check-homepage-tf.sh && terraform -chdir=terraform init -backend=false && terraform -chdir=terraform validate`

Expected: script prints `ok`. Validate prints `Success! The configuration is valid.`

- [ ] **Step 5: Commit**

```bash
git add scripts/check-homepage-tf.sh terraform/locals.tf terraform/pocket-id.tf terraform/coder.tf
git commit -m "$(cat << 'EOF'
feat: annotate Pocket ID and Coder Ingresses for Homepage

Those Tailscale Ingresses are Terraform-owned, so discovery labels live next to the hairpin annotation instead of in Helm values.

EOF
)"
```

### Task 3: Homepage Argo manifests

**Files:**
- Create: `argocd/apps/homepage/serviceaccount.yaml`
- Create: `argocd/apps/homepage/rbac.yaml`
- Create: `argocd/apps/homepage/configmap.yaml`
- Create: `argocd/apps/homepage/deployment.yaml`
- Create: `argocd/apps/homepage/service.yaml`
- Create: `argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml`
- Modify: `argocd/config/features.yaml` (append `app-homepage`, `enabled: "false"`)
- Test: `scripts/check-homepage-manifests.sh`

**Interfaces:**
- Consumes: none from Terraform yet. The Deployment names objects Task 4 and Task 5 must create.
- Produces:
  - Namespace `homepage` on every namespaced object.
  - ServiceAccount `homepage` with `automountServiceAccountToken: true` and no `secrets` list.
  - ClusterRole `homepage` and ClusterRoleBinding `homepage` (subject namespace `homepage`).
  - ConfigMap `homepage` with keys `kubernetes.yaml`, `services.yaml`, `bookmarks.yaml`, `widgets.yaml`, `settings.yaml`, `docker.yaml`, `custom.css`, `custom.js`.
  - Deployment `homepage`, container `homepage`, port 3000, `serviceAccountName: homepage`.
  - Env from ConfigMap `homepage-public`: `HOMEPAGE_EXTERNAL_URL`, `HOMEPAGE_ALLOWED_HOST`, `HOMEPAGE_OIDC_ISSUER`.
  - Env `HOMEPAGE_ALLOWED_HOSTS` = `$(HOMEPAGE_ALLOWED_HOST),$(MY_POD_IP):3000` with `HOMEPAGE_ALLOWED_HOST` and `MY_POD_IP` declared earlier in `env`.
  - Env literals `HOMEPAGE_AUTH_ENABLED=true`, `HOMEPAGE_OIDC_AUTO_LOGIN=true`.
  - `HOMEPAGE_AUTH_SECRET` from Secret `homepage-auth` key `HOMEPAGE_AUTH_SECRET`.
  - `HOMEPAGE_OIDC_CLIENT_ID` and `HOMEPAGE_OIDC_CLIENT_SECRET` from Secret `homepage-oidc` keys `client_id` and `client_secret`.
  - Service `homepage` port 3000, selector `app.kubernetes.io/name: homepage`.

- [ ] **Step 1: Write the failing test**

Create `scripts/check-homepage-manifests.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
dir=argocd/apps/homepage

test -f "$dir/deployment.yaml"
img=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' "$dir/deployment.yaml")
test "$img" = "ghcr.io/gethomepage/homepage:v2.4.0"
replicas=$(yq -r 'select(.kind == "Deployment") | .spec.replicas' "$dir/deployment.yaml")
test "$replicas" = "1"

if grep -n 'kubernetes.io/service-account-token\|secrets:' "$dir/serviceaccount.yaml" "$dir/rbac.yaml"; then
  echo "static service-account token is not used on Kubernetes 1.33" >&2
  exit 1
fi

# Inline env values may only be the non-secret settings.
names=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.value != null) | .name' "$dir/deployment.yaml")
printf '%s\n' "$names" | grep -qx 'HOMEPAGE_ALLOWED_HOSTS'
printf '%s\n' "$names" | grep -qx 'HOMEPAGE_AUTH_ENABLED'
printf '%s\n' "$names" | grep -qx 'HOMEPAGE_OIDC_AUTO_LOGIN'
if printf '%s\n' "$names" | grep -qx 'HOMEPAGE_AUTH_SECRET'; then
  echo "HOMEPAGE_AUTH_SECRET is an inline env value" >&2
  exit 1
fi
if printf '%s\n' "$names" | grep -q 'OIDC_CLIENT\|AUTH_PASSWORD\|OIDC_SCOPE'; then
  echo "OIDC client material, a password, or an explicit scope is an inline env value" >&2
  exit 1
fi

hosts=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_ALLOWED_HOSTS") | .value' "$dir/deployment.yaml")
test "$hosts" = '$(HOMEPAGE_ALLOWED_HOST),$(MY_POD_IP):3000'

yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_AUTH_SECRET") | .valueFrom.secretKeyRef.name == "homepage-auth"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_OIDC_CLIENT_SECRET") | .valueFrom.secretKeyRef.name == "homepage-oidc"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_OIDC_CLIENT_ID") | .valueFrom.secretKeyRef.key == "client_id"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.serviceAccountName == "homepage"' "$dir/deployment.yaml" >/dev/null

mode=$(yq -r 'select(.kind == "ConfigMap" and .metadata.name == "homepage") | .data["kubernetes.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$mode" | grep -q 'mode: cluster'
printf '%s\n' "$mode" | grep -q 'ingress: true'
if printf '%s\n' "$mode" | grep -Eq 'traefik:|gateway:'; then
  echo "kubernetes.yaml enables traefik or gateway" >&2
  exit 1
fi

services=$(yq -r '.data["services.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$services" | grep -qx '[]'
widgets=$(yq -r '.data["widgets.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$widgets" | grep -qx '[]'
bookmarks=$(yq -r '.data["bookmarks.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$bookmarks" | grep -qx '[]'
if printf '%s\n' "$bookmarks" | grep -qi 'router\|truenas.example.com\|href:'; then
  echo "bookmarks invented a static URL" >&2
  exit 1
fi

if grep -n 'traefik.io\|gateway.networking.k8s.io' "$dir/rbac.yaml"; then
  echo "ClusterRole includes traefik or gateway" >&2
  exit 1
fi
yq -e 'select(.kind == "ClusterRoleBinding") | .subjects[0].namespace == "homepage"' "$dir/rbac.yaml" >/dev/null

if find "$dir" -mindepth 2 -name '*.yaml' -print | grep -q .; then
  echo "nested yaml is not synced; ApplicationSet directory.recurse is false" >&2
  exit 1
fi
test -f "$dir/sopssecret-homepage-auth.enc.yaml"
grep -q 'ENC\[AES256_GCM' "$dir/sopssecret-homepage-auth.enc.yaml"
if grep -E '^[[:space:]]*HOMEPAGE_AUTH_SECRET: [^E]' "$dir/sopssecret-homepage-auth.enc.yaml"; then
  echo "auth secret is not encrypted" >&2
  exit 1
fi

yq -e '.[] | select(.name == "app-homepage") | .enabled == "false"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | .wave == "10"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | .sourceKind == "directory"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | .sourcePath == "argocd/apps/homepage"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | has("homepage") | not' argocd/config/features.yaml >/dev/null

echo "ok"
```

```bash
chmod +x scripts/check-homepage-manifests.sh
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `./scripts/check-homepage-manifests.sh`

Expected: exit non-zero because `argocd/apps/homepage/deployment.yaml` does not exist.

- [ ] **Step 3: Write the manifests**

`argocd/apps/homepage/serviceaccount.yaml`:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: homepage
  namespace: homepage
  labels:
    app.kubernetes.io/name: homepage
automountServiceAccountToken: true
```

`argocd/apps/homepage/rbac.yaml`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: homepage
  labels:
    app.kubernetes.io/name: homepage
rules:
  - apiGroups: [""]
    resources: ["namespaces", "pods", "nodes"]
    verbs: ["get", "list"]
  - apiGroups: ["extensions", "networking.k8s.io"]
    resources: ["ingresses"]
    verbs: ["get", "list"]
  - apiGroups: ["metrics.k8s.io"]
    resources: ["nodes", "pods"]
    verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: homepage
  labels:
    app.kubernetes.io/name: homepage
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: homepage
subjects:
  - kind: ServiceAccount
    name: homepage
    namespace: homepage
```

`argocd/apps/homepage/configmap.yaml`:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: homepage
  namespace: homepage
  labels:
    app.kubernetes.io/name: homepage
data:
  kubernetes.yaml: |
    mode: cluster
    ingress: true
  services.yaml: |
    []
  bookmarks.yaml: |
    []
  widgets.yaml: |
    []
  settings.yaml: |
    title: Homelab
  docker.yaml: ""
  custom.css: ""
  custom.js: ""
```

`argocd/apps/homepage/service.yaml`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: homepage
  namespace: homepage
  labels:
    app.kubernetes.io/name: homepage
spec:
  type: ClusterIP
  ports:
    - port: 3000
      targetPort: http
      protocol: TCP
      name: http
  selector:
    app.kubernetes.io/name: homepage
```

`argocd/apps/homepage/deployment.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: homepage
  namespace: homepage
  labels:
    app.kubernetes.io/name: homepage
spec:
  revisionHistoryLimit: 3
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: homepage
  template:
    metadata:
      labels:
        app.kubernetes.io/name: homepage
    spec:
      serviceAccountName: homepage
      automountServiceAccountToken: true
      containers:
        - name: homepage
          image: ghcr.io/gethomepage/homepage:v2.4.0
          imagePullPolicy: IfNotPresent
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
            runAsNonRoot: true
            runAsUser: 1000
            runAsGroup: 1000
            seccompProfile:
              type: RuntimeDefault
          ports:
            - name: http
              containerPort: 3000
              protocol: TCP
          env:
            - name: HOMEPAGE_ALLOWED_HOST
              valueFrom:
                configMapKeyRef:
                  name: homepage-public
                  key: HOMEPAGE_ALLOWED_HOST
            - name: HOMEPAGE_EXTERNAL_URL
              valueFrom:
                configMapKeyRef:
                  name: homepage-public
                  key: HOMEPAGE_EXTERNAL_URL
            - name: HOMEPAGE_OIDC_ISSUER
              valueFrom:
                configMapKeyRef:
                  name: homepage-public
                  key: HOMEPAGE_OIDC_ISSUER
            - name: MY_POD_IP
              valueFrom:
                fieldRef:
                  fieldPath: status.podIP
            - name: HOMEPAGE_ALLOWED_HOSTS
              value: "$(HOMEPAGE_ALLOWED_HOST),$(MY_POD_IP):3000"
            - name: HOMEPAGE_AUTH_ENABLED
              value: "true"
            - name: HOMEPAGE_OIDC_AUTO_LOGIN
              value: "true"
            - name: HOMEPAGE_AUTH_SECRET
              valueFrom:
                secretKeyRef:
                  name: homepage-auth
                  key: HOMEPAGE_AUTH_SECRET
            - name: HOMEPAGE_OIDC_CLIENT_ID
              valueFrom:
                secretKeyRef:
                  name: homepage-oidc
                  key: client_id
            - name: HOMEPAGE_OIDC_CLIENT_SECRET
              valueFrom:
                secretKeyRef:
                  name: homepage-oidc
                  key: client_secret
          livenessProbe:
            httpGet:
              path: /api/healthcheck
              port: http
            initialDelaySeconds: 5
            periodSeconds: 15
          volumeMounts:
            - { mountPath: /app/config/kubernetes.yaml, name: homepage-config, subPath: kubernetes.yaml }
            - { mountPath: /app/config/services.yaml, name: homepage-config, subPath: services.yaml }
            - { mountPath: /app/config/bookmarks.yaml, name: homepage-config, subPath: bookmarks.yaml }
            - { mountPath: /app/config/widgets.yaml, name: homepage-config, subPath: widgets.yaml }
            - { mountPath: /app/config/settings.yaml, name: homepage-config, subPath: settings.yaml }
            - { mountPath: /app/config/docker.yaml, name: homepage-config, subPath: docker.yaml }
            - { mountPath: /app/config/custom.css, name: homepage-config, subPath: custom.css }
            - { mountPath: /app/config/custom.js, name: homepage-config, subPath: custom.js }
            - { mountPath: /app/config/logs, name: logs }
      volumes:
        - name: homepage-config
          configMap:
            name: homepage
        - name: logs
          emptyDir: {}
```

Encrypt the auth secret. `.sops.yaml` supplies the age recipient for `argocd/**/*.enc.yaml`; encrypt does not need the private key. The plaintext file is replaced in place:

```bash
auth_secret=$(openssl rand -base64 32)
test "${#auth_secret}" -ge 32
cat > argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml << EOF
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: homepage-auth
  namespace: homepage
  annotations:
    argocd.argoproj.io/sync-options: Replace=true
    argocd.argoproj.io/sync-wave: "-1"
spec:
  secretTemplates:
    - name: homepage-auth
      stringData:
        HOMEPAGE_AUTH_SECRET: ${auth_secret}
EOF
sops --encrypt --in-place argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml
unset auth_secret
```

Append to `argocd/config/features.yaml`:

```yaml
- name: app-homepage
  enabled: "false"
  autoSync: "true"
  sourceKind: directory
  sourcePath: argocd/apps/homepage
  namespace: homepage
  wave: "10"
```

Leave `enabled: "false"` until Task 6. Do not add a `homepage:` block on this entry (that would try to discover the dashboard as one of its own tiles, and this entry is not app-template). The Deployment references Secret `homepage-oidc` and ConfigMap `homepage-public`, which Tasks 4 and 5 create.

- [ ] **Step 4: Run the test to verify it passes**

Run: `./scripts/check-homepage-manifests.sh && ./scripts/check-homepage-appset.sh`

Expected: both scripts print `ok` and exit 0. `git diff -- argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml` shows `ENC[AES256_GCM` and no raw secret line you generated.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-homepage-manifests.sh argocd/apps/homepage argocd/config/features.yaml
git commit -m "$(cat << 'EOF'
feat: add the Homepage dashboard manifests

Official YAML, pinned v2.4.0, with auth material only via secretKeyRef so the dashboard can be synced after the Terraform URL and OIDC secret exist.

EOF
)"
```

### Task 4: Terraform URL and Tailscale Ingress

**Files:**
- Create: `terraform/homepage.tf`
- Modify: `terraform/variables.tf` (immediately after the `coder_enabled` variable)
- Modify: `terraform-dev/variables.tf` (immediately after the `coder_enabled` variable)
- Modify: `terraform-dev/main.tf` (module argument immediately after `coder_enabled = var.coder_enabled`)
- Modify: `examples/disaster-recovery/variables.tf` (immediately after the `coder_enabled` variable)
- Modify: `examples/disaster-recovery/main.tf` (module argument immediately after `coder_enabled = var.coder_enabled`)
- Test: `scripts/check-homepage-tf.sh` (extended) and `terraform validate`

**Interfaces:**
- Consumes: Deployment env contract from Task 3. `local.pocket_id_app_url` from `terraform/pocket-id.tf`. `local.tailscale_ingress_annotations` and `local.ts_suffix`.
- Produces: `var.homepage_enabled` (`bool`, default `false`). When true: namespace `homepage`, ConfigMap `homepage-public` with keys `HOMEPAGE_EXTERNAL_URL` (`https://homepage${ts_suffix}.${tailnet}.ts.net`), `HOMEPAGE_ALLOWED_HOST` (same host, no scheme), `HOMEPAGE_OIDC_ISSUER` (`local.pocket_id_app_url`), and Ingress `homepage` class `tailscale`, backend service `homepage` port `3000`, annotations `local.tailscale_ingress_annotations` only. `local.homepage_url` is that same URL and is safe to read when the flag is false (the resources are counted).

- [ ] **Step 1: Extend the failing test**

Append to `scripts/check-homepage-tf.sh` before the final `echo "ok"`:

```bash
grep -q 'variable "homepage_enabled"' terraform/variables.tf
grep -q 'variable "homepage_enabled"' terraform-dev/variables.tf
grep -q 'variable "homepage_enabled"' examples/disaster-recovery/variables.tf
grep -q 'homepage_enabled *= var.homepage_enabled' terraform-dev/main.tf
grep -q 'homepage_enabled *= var.homepage_enabled' examples/disaster-recovery/main.tf
grep -q 'name      = "homepage-public"' terraform/homepage.tf
grep -q 'HOMEPAGE_OIDC_ISSUER  = local.pocket_id_app_url' terraform/homepage.tf
grep -q 'HOMEPAGE_ALLOWED_HOST' terraform/homepage.tf
if grep -n 'HOMEPAGE_ALLOWED_HOSTS' terraform/homepage.tf; then
  echo "pod IP expansion belongs on the Deployment, not the ConfigMap" >&2
  exit 1
fi
if grep -n 'gethomepage.dev' terraform/homepage.tf; then
  echo "homepage ingress must not be a discovered tile" >&2
  exit 1
fi
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `./scripts/check-homepage-tf.sh`

Expected: exit 1 because `variable "homepage_enabled"` is absent. The Task 2 checks still pass.

- [ ] **Step 3: Add the flag, ConfigMap, and Ingress**

Add to `terraform/variables.tf`, `terraform-dev/variables.tf`, and `examples/disaster-recovery/variables.tf`, immediately after `coder_enabled`:

```hcl
# Homepage (ADR-013) — TF owns namespace + Tailscale Ingress + public URL ConfigMap only.
variable "homepage_enabled" {
  description = "Enable Homepage namespace, homepage-public ConfigMap, and Tailscale Ingress (workload stays Argo)"
  type        = bool
  default     = false
}
```

Add to `terraform-dev/main.tf` and `examples/disaster-recovery/main.tf` immediately after `coder_enabled = var.coder_enabled`:

```hcl
  homepage_enabled               = var.homepage_enabled
```

Create `terraform/homepage.tf`:

```hcl
# Homepage public URL (ADR-013). Workload stays Argo Application app-homepage.
# Ingress is Terraform-owned, same as Pocket ID and Coder, and is not itself
# a discovered tile. The namespace is shared with that Argo app, same as
# kubernetes_namespace_v1.coder.

locals {
  homepage_namespace = "homepage"
  homepage_ts_host   = "homepage${local.ts_suffix}"
  homepage_url       = "https://${local.homepage_ts_host}.${var.tailnet_network_name}.ts.net"
  homepage_service   = "homepage"
  homepage_port      = 3000
}

resource "kubernetes_namespace_v1" "homepage" {
  count = var.homepage_enabled ? 1 : 0

  metadata {
    name = local.homepage_namespace
  }
}

resource "kubernetes_config_map_v1" "homepage_public" {
  count = var.homepage_enabled ? 1 : 0

  metadata {
    name      = "homepage-public"
    namespace = kubernetes_namespace_v1.homepage[0].metadata[0].name
  }

  data = {
    HOMEPAGE_EXTERNAL_URL = local.homepage_url
    HOMEPAGE_ALLOWED_HOST = "${local.homepage_ts_host}.${var.tailnet_network_name}.ts.net"
    HOMEPAGE_OIDC_ISSUER  = local.pocket_id_app_url
  }
}

resource "kubernetes_ingress_v1" "homepage_tailscale" {
  count = var.homepage_enabled ? 1 : 0

  metadata {
    name        = "homepage"
    namespace   = kubernetes_namespace_v1.homepage[0].metadata[0].name
    annotations = local.tailscale_ingress_annotations
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.homepage_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.homepage_service
              port {
                number = local.homepage_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.homepage_public]
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `terraform -chdir=terraform fmt && terraform -chdir=terraform-dev fmt && terraform -chdir=examples/disaster-recovery fmt && ./scripts/check-homepage-tf.sh && terraform -chdir=terraform init -backend=false && terraform -chdir=terraform validate`

Expected: script prints `ok`. Validate prints `Success! The configuration is valid.`

If `terraform fmt` wraps the `homepage_enabled` module argument onto one line, the grep `homepage_enabled *= var.homepage_enabled` still matches.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-homepage-tf.sh terraform/homepage.tf terraform/variables.tf terraform-dev/variables.tf terraform-dev/main.tf examples/disaster-recovery/variables.tf examples/disaster-recovery/main.tf
git commit -m "$(cat << 'EOF'
feat: add the Homepage Tailscale ingress and public URL

The dashboard host, allowed host, and Pocket ID issuer stay in Terraform with the other MagicDNS ingresses, and the flag defaults off.

EOF
)"
```

### Task 5: Pocket ID client and seeded secret

**Files:**
- Modify: `terraform/pocketid-oidc.tf` (append after `pocketid_client.argocd`)
- Modify: `docs/oidc-pocket-id.md` (packaging table, Layer 3 steps, import note)
- Test: `scripts/check-homepage-tf.sh` (extended) and `terraform validate`

**Interfaces:**
- Consumes: `local.homepage_url` and `kubernetes_namespace_v1.homepage` from Task 4. `var.pocketid_oidc_enabled`. Deployment `secretKeyRef` name `homepage-oidc` keys `client_id` and `client_secret` from Task 3.
- Produces: `pocketid_group.homepage_users` (`name = "homepage-users"`), `pocketid_client.homepage` (`client_id = "homepage"`, `pkce_enabled = true`, `is_public = false`, `allowed_user_groups` that group, `callback_urls = ["${local.homepage_url}/api/auth/callback/homepage-oidc"]`). `kubernetes_secret_v1.homepage_oidc` in namespace `homepage` with data `client_id` and `client_secret`. Count for all three is `var.pocketid_oidc_enabled && var.homepage_enabled`.

- [ ] **Step 1: Extend the failing test**

Append to `scripts/check-homepage-tf.sh` before `echo "ok"`:

```bash
grep -q 'resource "pocketid_group" "homepage_users"' terraform/pocketid-oidc.tf
grep -q 'name          = "homepage-users"' terraform/pocketid-oidc.tf
grep -q 'resource "pocketid_client" "homepage"' terraform/pocketid-oidc.tf
grep -q 'client_id    = "homepage"' terraform/pocketid-oidc.tf
awk '/resource "pocketid_client" "homepage"/,/^}/' terraform/pocketid-oidc.tf | grep -q 'pkce_enabled = true'
awk '/resource "pocketid_client" "homepage"/,/^}/' terraform/pocketid-oidc.tf | grep -q 'is_public    = false'
grep -q 'api/auth/callback/homepage-oidc' terraform/pocketid-oidc.tf
grep -q 'resource "kubernetes_secret_v1" "homepage_oidc"' terraform/pocketid-oidc.tf
grep -q 'count = var.pocketid_oidc_enabled && var.homepage_enabled ? 1 : 0' terraform/pocketid-oidc.tf
grep -q 'homepage-users' docs/oidc-pocket-id.md
grep -q 'api/auth/callback/homepage-oidc' docs/oidc-pocket-id.md
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `./scripts/check-homepage-tf.sh`

Expected: exit 1 because `pocketid_client.homepage` is absent.

- [ ] **Step 3: Add the group, client, secret, and the operator note**

Append to `terraform/pocketid-oidc.tf`:

```hcl
resource "pocketid_group" "homepage_users" {
  count = var.pocketid_oidc_enabled && var.homepage_enabled ? 1 : 0

  name          = "homepage-users"
  friendly_name = "Homepage users"
}

resource "pocketid_client" "homepage" {
  count = var.pocketid_oidc_enabled && var.homepage_enabled ? 1 : 0

  name         = "Homepage"
  client_id    = "homepage"
  is_public    = false
  pkce_enabled = true

  callback_urls       = ["${local.homepage_url}/api/auth/callback/homepage-oidc"]
  allowed_user_groups = [pocketid_group.homepage_users[0].id]
}

# ADR-005 exception, same as Secret/coder-oidc: the provider returns the
# client secret only at create time, so Terraform seeds it. The Homepage
# Deployment reads secretKeyRef homepage-oidc keys client_id / client_secret.
resource "kubernetes_secret_v1" "homepage_oidc" {
  count = var.pocketid_oidc_enabled && var.homepage_enabled ? 1 : 0

  metadata {
    name      = "homepage-oidc"
    namespace = kubernetes_namespace_v1.homepage[0].metadata[0].name
  }

  data = {
    client_id     = pocketid_client.homepage[0].id
    client_secret = pocketid_client.homepage[0].client_secret
  }

  depends_on = [pocketid_client.homepage]
}
```

In `docs/oidc-pocket-id.md`, change the packaging-table cell `OIDC clients (Immich, Coder, Argo CD)` so it reads `OIDC clients (Immich, Coder, Argo CD, Homepage)`.

After the numbered Argo CD step (step 6 under "Layer 3"), add:

```markdown
7. **Homepage:** with `homepage_enabled=true`, the same apply creates group
   **homepage-users**, client **homepage**, and cluster `Secret/homepage-oidc`
   (TF-managed — do not commit the OIDC client secret to a SopsSecret).
   Callback is `{homepage URL}/api/auth/callback/homepage-oidc`
   (`local.homepage_url` in Terraform). Add the human user to
   **homepage-users**. Homepage does not filter claims; a user outside the
   group is denied by Pocket ID.
```

In the import note, change `Do not terraform import argocd or coder.` to `Do not terraform import argocd, coder, or homepage.`

- [ ] **Step 4: Run the test to verify it passes**

Run: `terraform -chdir=terraform fmt && ./scripts/check-homepage-tf.sh && terraform -chdir=terraform validate`

Expected: script prints `ok`. Validate prints `Success! The configuration is valid.`

- [ ] **Step 5: Commit**

```bash
git add scripts/check-homepage-tf.sh terraform/pocketid-oidc.tf docs/oidc-pocket-id.md
git commit -m "$(cat << 'EOF'
feat: add the Homepage Pocket ID client

Access is the homepage-users group on a confidential client, and the create-time secret is seeded into the cluster the way Coder's is.

EOF
)"
```

### Task 6: Enable the app and check acceptance

Keep `app-homepage` `enabled: "false"` in Git until Terraform has been applied with `homepage_enabled=true` (namespace, `homepage-public`, Ingress, `Secret/homepage-oidc`). Flipping it to `"true"` in the same merge as the first enable of that TF flag races Argo and leaves the app Degraded. Homelab sequence: TF apply, then a follow-up commit that sets `enabled: "true"`.

**Files:**
- Modify: `argocd/config/features.yaml` (`app-homepage` `enabled`)
- Modify: `scripts/check-homepage-manifests.sh` (expect `enabled: "true"`)
- Test: `scripts/check-homepage-manifests.sh`, then the homelab `kubectl` checks when that context is current

**Interfaces:**
- Consumes: every contract above. `app-homepage` exists with `enabled: "false"`, `wave: "10"`, `sourcePath: argocd/apps/homepage`.
- Produces: `app-homepage` `enabled: "true"`.

- [ ] **Step 1: Update the test so the current flag fails**

In `scripts/check-homepage-manifests.sh`, replace:

```bash
yq -e '.[] | select(.name == "app-homepage") | .enabled == "false"' argocd/config/features.yaml >/dev/null
```

with:

```bash
yq -e '.[] | select(.name == "app-homepage") | .enabled == "true"' argocd/config/features.yaml >/dev/null
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `./scripts/check-homepage-manifests.sh`

Expected: exit non-zero because `enabled` is still `"false"`.

- [ ] **Step 3: Enable the Application**

Set `app-homepage` `enabled: "true"` in `argocd/config/features.yaml`.

- [ ] **Step 4: Run the local tests**

Run: `./scripts/check-homepage-appset.sh && ./scripts/check-homepage-manifests.sh && ./scripts/check-homepage-tf.sh`

Expected: each script prints `ok`.

- [ ] **Step 5: Homelab acceptance**

Run `kubectl config current-context`. Continue only when that context is the homelab, not the k3d context. Do not apply `terraform/` against k3d. In the decrypted tfvars (not committed), set `homepage_enabled = true` and keep `pocketid_oidc_enabled = true`. Apply Terraform before the workload:

```bash
terraform -chdir=terraform apply
kubectl apply -f argocd/apps/homepage/serviceaccount.yaml -f argocd/apps/homepage/rbac.yaml -f argocd/apps/homepage/configmap.yaml -f argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml -f argocd/apps/homepage/deployment.yaml -f argocd/apps/homepage/service.yaml
```

`kubectl apply` is the pre-merge check. ApplicationSet `revision: HEAD` does not sync this feature branch. The Deployment stays unready until ConfigMap `homepage-public` and Secret `homepage-oidc` exist, and until the SOPS operator has materialized Secret `homepage-auth`. Add your Pocket ID user to group `homepage-users` in the Pocket ID UI. Do not merge until this apply has succeeded. After merge, Argo CD adopts the same objects.

```bash
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl get ingress -A -o jsonpath='{range .items[*]}{.metadata.annotations["gethomepage.dev/enabled"]}:{.metadata.name}{"\n"}{end}' | grep true
kubectl get ingress -A -o json | jq -e '[.items[] | select(.metadata.annotations["gethomepage.dev/enabled"]=="true") | select(.metadata.annotations["gethomepage.dev/href"] != null and .metadata.annotations["gethomepage.dev/pod-selector"] != null and .metadata.annotations["gethomepage.dev/pod-selector"] != "")] | length == 3'
kubectl get pods -n atuin -l app.kubernetes.io/instance=app-atuin --no-headers | grep -q .
kubectl get pods -n pocket-id -l app.kubernetes.io/instance=platform-pocket-id --no-headers | grep -q .
kubectl get pods -n coder -l app.kubernetes.io/instance=platform-coder --no-headers | grep -q .
kubectl get deploy -n homepage homepage -o yaml | grep -E 'value:.*SECRET|value:.*client_secret' && exit 1 || true
kubectl get deploy -n homepage homepage -o json | jq -e '[.spec.template.spec.containers[0].env[] | select(.valueFrom.secretKeyRef != null)] | length == 3'
```

Expected:
- The `grep true` lines are exactly three names: the Atuin chart Ingress, `pocket-id`, and `coder`.
- The `jq` length check prints `true`.
- Each `kubectl get pods -l` prints at least one pod. An empty list means the `pod-selector` does not match the release name; fix that annotation before calling the tile done.
- APIService `v1beta1.metrics.k8s.io` is `Available`. The tile's up/down state comes from the pod list. CPU and memory numbers on the tile need this API. If it is not `Available`, do not install another metrics-server in this change. Record that resource numbers are blank and still treat a matching pod phase as the status check.
- The deploy JSON check prints `true` (three `secretKeyRef` env entries: auth secret, client id, client secret).
- A browser session as a `homepage-users` member lands on the dashboard via Pocket ID. Each of the three tiles opens the service and shows pod status. There is no TrueNAS or router bookmark. A Pocket ID user who is not in `homepage-users` is denied. Break-glass for a broken redirect is `https://homepage.<tailnet>.ts.net/auth/signin?autologin=0`.

- [ ] **Step 6: Commit**

```bash
git add argocd/config/features.yaml scripts/check-homepage-manifests.sh
git commit -m "$(cat << 'EOF'
feat: enable the Homepage Application

The dashboard syncs at wave 10, after Pocket ID, once the Terraform URL and OIDC secret are the cluster-side dependencies.

EOF
)"
```

If Step 5 could not be run because the kubecontext was not the homelab, leave the commit in place and report that the kubectl checks are still outstanding. Do not create an empty follow-up commit.
