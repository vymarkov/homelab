# OneTimeSecret (ADR-028 answers) + ADR-026 layered valueFiles Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close ADR-028 open questions in Git (docs + day-2 OTS on `platform-apps`) and amend ADR-026 so profile overlays can layer extra Helm `valueFiles`. Live **k3d** verification (Task 8) is required before the work is done.

**Architecture:** First unlock layered `valueFiles` in the ApplicationSet + CI overlay check. Then ship OTS as Argo app-template (OTS + Valkey) in `platform-apps`, CNPG Database/role, one SopsSecret, TF ConfigMap `onetimesecret-config` + Pocket ID OIDC Secret, chart Ingress with per-profile hosts, Mailpit (k3d) / Resend (prod) SMTP.

**Tech Stack:** Argo CD ApplicationSet, bjw-s app-template 4.6.2, OneTimeSecret v0.26.19, Valkey 8.1.11, CNPG, SOPS/age, Terraform kubernetes + pocketid providers, Resend SMTP, Mailpit.

**Spec:** `docs/superpowers/specs/2026-11-07-onetimesecret-open-questions-design.md`

## Global Constraints

- Chart: app-template **4.6.2** from `https://bjw-s-labs.github.io/helm-charts`
- Image: `docker.io/onetimesecret/onetimesecret:v0.26.19@sha256:eb630051046042195a1dee73367f4f02a33ab3275bdc4d77a5d2c3dba88d3f0e`
- Valkey: `docker.io/valkey/valkey:8.1.11@sha256:8f836008e0986c36adf50da714c7060cf689dbb335f61fe077939d90fa650809`
- Namespace: **`platform-apps`** only; objects `onetimesecret` / `onetimesecret-*`
- ConfigMap name: **`onetimesecret-config`** (`HOST`, `OIDC_ISSUER`)
- One Secret name: **`onetimesecret`** (app + Valkey); TF Secret **`onetimesecret-oidc`**
- `FROM_EMAIL=secrets@lazyorange.xyz`; Resend SMTP host `smtp.resend.com`
- Auth: `AUTH_REQUIRED=false`; trusted proxy depth/1; Homepage group **Tools**
- Overlay rule: keys `name`, `enabled`, optional `valueFiles` (list of basenames)
- Host formula: Ingress host `onetimesecret${ts_suffix}` where `ts_suffix = env=="prod" ? "" : "-${env}"` (same as Backstage/Verdaccio)
- Never apply `terraform/` (prod Neon) against k3d; use `examples/complete/`
- Never commit decrypted secrets / `.env` / age keys
- Commit steps are **optional** unless the user asked to commit
- Agents must not `terraform apply` prod/DR; operator applies TF before merge when needed
- **Required merge gate:** Task 8 live verification on the local **k3d** cluster (`just k3d-up` → `examples/complete`) is mandatory — same rule as AGENTS.md **Required live k3d verify**. Do not mark the plan complete, check off TODO.md, or treat the implement PR as done until Task 8 Steps 1–7 pass (or a step is explicitly waived in writing by the owner with reason). Helm template / CI alone is not enough.

## File map

| Path | Responsibility |
| --- | --- |
| `argocd/bootstrap/applicationset.yaml` | Layer overlay `valueFiles` after base `valueFile` |
| `scripts/check-features-overlays.sh` | Allow/validate `valueFiles`; allow OTS extras; tolerate intentional templatePatch delta vs master |
| `scripts/testdata/features-overlays/*` | Fixtures for new overlay schema |
| `docs/decisions/ADR-026-verdaccio-npm-registry.md` | Overlay rule amendment |
| `docs/decisions/ADR-028-onetimesecret.md` | Align Decision/Open questions with spec |
| `docs/superpowers/specs/2026-11-07-onetimesecret-open-questions-design.md` | Status → approved |
| `argocd/config/features.yaml` | Three OTS entries (base `enabled: "false"`) |
| `argocd/config/features.k3d.yaml` / `features.prod.yaml` | Enable OTS + k3d `valueFiles` |
| `argocd/onetimesecret/postgresql-database.yaml` | CNPG Database + citext |
| `argocd/onetimesecret/sopssecret-postgresql-onetimesecret-role.enc.yaml` | CNPG role password |
| `argocd/platform/cnpg-cluster/values.yaml` | Role `onetimesecret` stanza |
| `argocd/apps/onetimesecret/values.yaml` | Shared Helm values |
| `argocd/apps/onetimesecret/values-k3d.yaml` | k3d host + Mailpit SMTP |
| `argocd/apps/onetimesecret/values-prod.yaml` | prod host + Resend SMTP non-secrets |
| `argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml` | App/Valkey/SMTP secret material |
| `terraform/onetimesecret.tf` | ConfigMap + locals (no Ingress) |
| `terraform/pocketid-oidc.tf` | Group/client/Secret `onetimesecret-oidc` |
| `terraform/variables.tf` / `examples/complete/*` | `onetimesecret_enabled` |
| `terraform/network-policies.tf` | Allow Tailscale → 3000 when NP on |
| `TODO.md` | Mark OTS item done when shipped |

---

### Task 1: ADR-026 — overlay CI allows `valueFiles`

**Files:**
- Modify: `scripts/check-features-overlays.sh`
- Create: `scripts/testdata/features-overlays/valuefiles-ok.yaml`
- Create: `scripts/testdata/features-overlays/valuefiles-bad-type.yaml`
- Create: `scripts/testdata/features-overlays/valuefiles-missing-file.yaml` (name only; existence checked against a fake valuesPath — see steps)
- Modify: `scripts/testdata/features-overlays/extra-key.yaml` (keep failing on unknown keys)

**Interfaces:**
- Consumes: existing `check_overlay_file` / fixtures
- Produces: overlays may include `valueFiles: [basename, ...]`; CI fails on non-list / non-string elements / missing files under base `valuesPath`

- [ ] **Step 1: Add fixture that should pass**

Create `scripts/testdata/features-overlays/valuefiles-ok.yaml`:

```yaml
- name: app-atuin
  enabled: "true"
  valueFiles:
    - values-extra.yaml
```

Create an empty companion file the checker will resolve via base `valuesPath` for `app-atuin` (`argocd/apps/atuin/values-extra.yaml`) **only for the fixture run** — do **not** leave a permanent dummy in `argocd/apps/atuin/`. Instead, implement the existence check so fixture tests pass a `VALUES_PATH_OVERRIDE` or check existence only for real overlays under `argocd/config/features.*.yaml`, while fixture `valuefiles-ok.yaml` skips disk existence (schema-only). Prefer: **schema-only in fixture function; disk existence only when scanning live overlays.**

- [ ] **Step 2: Extend `check_overlay_file` key allow-list**

Replace the extra-keys grep with logic equivalent to:

```bash
extra_keys=$(yq -r '.[] | keys | .[]' "$overlay" | sort -u | grep -Ev '^(name|enabled|valueFiles)$' || true)
```

After the `enabled` string checks, add:

```bash
# valueFiles: optional list of non-empty strings (basenames only, no slashes)
bad_vf=$(yq -r '
  .[]
  | select(has("valueFiles"))
  | . as $e
  | if ($e.valueFiles | type) != "!!seq" then ($e.name + ": valueFiles must be a list")
    else ($e.valueFiles[] | select((type != "!!str") or (. == "") or (contains("/")) or (contains("\\")))
          | $e.name + ": bad valueFiles entry")
    end
' "$overlay" 2>/dev/null || true)
```

Fail if `bad_vf` is non-empty. Message must include `valueFiles`.

For **live** overlays only (the `for overlay in argocd/config/features.*.yaml` loop), after `check_overlay_file`, resolve each entry’s `valueFiles` against base `features.yaml` `valuesPath` and `test -f "$valuesPath/$basename"`.

- [ ] **Step 3: Wire fixtures**

```bash
expect_overlay_ok "$fixtures/valuefiles-ok.yaml"
expect_overlay_fail "$fixtures/extra-key.yaml" "may only have keys name and enabled"  # update expected text if message lists allowed keys
```

Update the error string in `check_overlay_file` to:

`overlay entries may only have keys name, enabled, and optional valueFiles`

Update `extra-key.yaml` expectation needle to match.

Add `valuefiles-bad-type.yaml`:

```yaml
- name: app-atuin
  enabled: "true"
  valueFiles: "values-k3d.yaml"
```

`expect_overlay_fail` with needle `valueFiles must be a list`.

- [ ] **Step 4: Run checker locally**

```bash
devbox run -- ./scripts/check-features-overlays.sh --no-against
```

Expected: `overlay fixtures ok` and live overlays pass; no OTS names yet.

- [ ] **Step 5: Optional commit**

```bash
git add scripts/check-features-overlays.sh scripts/testdata/features-overlays/
git commit -m "$(cat <<'EOF'
feat(argocd): allow optional valueFiles on features overlays

EOF
)"
```

---

### Task 2: ADR-026 — ApplicationSet layers `valueFiles`

**Files:**
- Modify: `argocd/bootstrap/applicationset.yaml` (`templatePatch` helm `valueFiles`)
- Modify: `scripts/check-features-overlays.sh` (`without_generators` / against compare)

**Interfaces:**
- Consumes: merged generator item with optional `.valueFiles` (array of basenames)
- Produces: Argo Application helm `valueFiles` = base file then each overlay basename under `$values/{{valuesPath}}/`

- [ ] **Step 1: Patch `templatePatch` helm valueFiles**

In `argocd/bootstrap/applicationset.yaml`, replace the single-entry `valueFiles:` block with:

```yaml
          helm:
            valueFiles:
              - $values/{{ .valuesPath }}/{{ .valueFile }}
              {{- if and (hasKey . "valueFiles") .valueFiles }}
              {{- range .valueFiles }}
              - $values/{{ $.valuesPath }}/{{ . }}
              {{- end }}
              {{- end }}
```

Keep the existing `valuesObject` homepage block unchanged after this.

- [ ] **Step 2: Fix `--against origin/master` templatePatch equality**

`check-features-overlays.sh` currently requires kustomize-built ApplicationSet templatePatch to match `${against}` except generators. The new range will fail that.

Update `without_generators` (or a new `normalize_template_patch`) so both sides strip the optional valueFiles range for comparison, e.g. Python/regex that reduces:

```text
valueFiles:
  - $values/{{ .valuesPath }}/{{ .valueFile }}
  {{- if and (hasKey . "valueFiles") .valueFiles }}
  ...
  {{- end }}
```

to only the first `- $values/.../{{ .valueFile }}` line before diffing against master. Keep a **positive** local assertion: render `app-atuin` with a synthetic item YAML that includes `valueFiles: [values.yaml]` via `scripts/homepage-appset-render` and assert the patch output lists two `$values/argocd/apps/atuin/...` entries (or run a small `go run` / yq test). Document the command in the script echo output.

- [ ] **Step 3: Verify**

```bash
devbox run -- ./scripts/check-features-overlays.sh --against origin/master
```

Expected: `ok` (or current success trailer).

```bash
# sanity: kustomize still builds
devbox run -- kubectl kustomize argocd/bootstrap >/dev/null
devbox run -- kubectl kustomize argocd/profiles/k3d >/dev/null
```

- [ ] **Step 4: Optional commit**

```bash
git add argocd/bootstrap/applicationset.yaml scripts/check-features-overlays.sh
git commit -m "$(cat <<'EOF'
feat(argocd): layer overlay valueFiles in ApplicationSet

EOF
)"
```

---

### Task 3: Docs — ADR-026 + ADR-028 + spec status

**Files:**
- Modify: `docs/decisions/ADR-026-verdaccio-npm-registry.md` (overlay rule §)
- Modify: `docs/decisions/ADR-028-onetimesecret.md`
- Modify: `docs/superpowers/specs/2026-11-07-onetimesecret-open-questions-design.md` (Status: approved)

**Interfaces:**
- Produces: ADRs match the approved spec; open questions Q6–Q12 marked closed with answers

- [ ] **Step 1: ADR-026 overlay rule**

Replace “only `name` and `enabled`” with: overlays may set `name`, `enabled`, and optional `valueFiles` (list of basenames under the app `valuesPath`), layered after base `valueFile`. Point at ApplicationSet + `check-features-overlays.sh`. Do not rewrite unrelated Verdaccio sections.

- [ ] **Step 2: ADR-028 alignment**

Update Recommendation/Decision/Consequences/Open questions to match the spec table:

- Namespace `platform-apps` (not dedicated ns)
- Chart Ingress + layered values; TF ConfigMap `onetimesecret-config`
- Q6 Resend/Mailpit; Q7 k3d+prod on; Q8 Tools; Q9 depth/1; Q10 `AUTH_REQUIRED=false`; Q11 Reloader yes; Q12 one Secret
- Mark open questions **closed** with those answers
- Status: keep Proposed until implement merges, or Accepted if repo convention accepts docs+plan — follow neighboring ADRs; if implement is separate PR, leave Proposed and say “answers locked in design spec …”

- [ ] **Step 3: Spec status**

Set design spec header Status to `approved; plan at docs/superpowers/plans/2026-11-07-onetimesecret-open-questions-plan.md`.

- [ ] **Step 4: Optional commit**

```bash
git add docs/decisions/ADR-026-verdaccio-npm-registry.md docs/decisions/ADR-028-onetimesecret.md docs/superpowers/specs/2026-11-07-onetimesecret-open-questions-design.md
git commit -m "$(cat <<'EOF'
docs: lock ADR-028 answers and ADR-026 valueFiles rule

EOF
)"
```

---

### Task 4: GitOps skeleton — features + CNPG Database/role

**Files:**
- Modify: `argocd/config/features.yaml`
- Modify: `argocd/config/features.k3d.yaml`
- Modify: `argocd/config/features.prod.yaml`
- Create: `argocd/onetimesecret/postgresql-database.yaml`
- Create: `argocd/onetimesecret/sopssecret-postgresql-onetimesecret-role.enc.yaml` (encrypt with sops)
- Modify: `argocd/platform/cnpg-cluster/values.yaml` (add role)
- Modify: `scripts/check-features-overlays.sh` (allowed extras lists)

**Interfaces:**
- Produces: three apps `app-onetimesecret-database`, `app-onetimesecret-secrets`, `app-onetimesecret`; CNPG Database `onetimesecret` with citext

- [ ] **Step 1: Database CR**

Create `argocd/onetimesecret/postgresql-database.yaml`:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: onetimesecret
  namespace: postgresql
spec:
  cluster:
    name: postgresql
  name: onetimesecret
  owner: onetimesecret
  ensure: present
  extensions:
    - name: citext
      ensure: present
```

- [ ] **Step 2: CNPG role stanza**

In `argocd/platform/cnpg-cluster/values.yaml`, add alongside `atuin`:

```yaml
    - name: onetimesecret
      ensure: present
      login: true
      inherit: true
      connectionLimit: -1
      passwordSecret:
        name: postgresql-onetimesecret-role
```

- [ ] **Step 3: Role SopsSecret**

Generate a URL-safe password; create plaintext then encrypt (same shape as Atuin role Secret: `kubernetes.io/basic-auth`, label `cnpg.io/reload: "true"`, keys `username=onetimesecret`, `password=...`). Path: `argocd/onetimesecret/sopssecret-postgresql-onetimesecret-role.enc.yaml`. Use repo age recipient from other SopsSecrets. **Do not** print the password in the PR description.

- [ ] **Step 4: features.yaml entries** (base all `enabled: "false"`)

```yaml
- name: app-onetimesecret-database
  enabled: "false"
  autoSync: "true"
  sourceKind: directory
  sourcePath: argocd/onetimesecret
  namespace: postgresql
  createNamespace: "false"
  wave: "5"

- name: app-onetimesecret-secrets
  enabled: "false"
  autoSync: "true"
  sourceKind: directory
  sourcePath: argocd/apps/onetimesecret/secrets
  namespace: platform-apps
  createNamespace: "false"
  wave: "5"

- name: app-onetimesecret
  enabled: "false"
  autoSync: "true"
  sourceKind: helm
  chartRepo: https://bjw-s-labs.github.io/helm-charts
  chart: app-template
  chartVersion: "4.6.2"
  valuesPath: argocd/apps/onetimesecret
  valueFile: values.yaml
  namespace: platform-apps
  createNamespace: "false"
  wave: "10"
  homepage:
    name: OneTimeSecret
    group: Tools
    icon: mdi:key-variant
    description: One-time secret links
    href: https://onetimesecret.tailc64409.ts.net
    podSelector: app.kubernetes.io/instance=app-onetimesecret
```

Note: single Homepage `href` is unsuffixed (prod). k3d uses suffixed MagicDNS — accepted ApplicationSet limitation (same class of issue as Atuin’s hardcoded href).

- [ ] **Step 5: Overlays**

`features.k3d.yaml` add:

```yaml
- name: app-onetimesecret-database
  enabled: "true"
- name: app-onetimesecret-secrets
  enabled: "true"
- name: app-onetimesecret
  enabled: "true"
  valueFiles:
    - values-k3d.yaml
```

`features.prod.yaml` add the same three enables with:

```yaml
  valueFiles:
    - values-prod.yaml
```

on `app-onetimesecret` only.

- [ ] **Step 6: Update allowed extras in `check-features-overlays.sh`**

Add to every allow-list JSON that currently permits `app-verdaccio` / ARC names:

`app-onetimesecret-database`, `app-onetimesecret-secrets`, `app-onetimesecret`

(both prod-vs-base and k3d/prod-vs-`${against}` sections).

- [ ] **Step 7: Verify**

```bash
devbox run -- ./scripts/check-features-overlays.sh --against origin/master
```

Expected: lists new apps under `k3d:` / `prod:`; `ok`.

- [ ] **Step 8: Optional commit**

```bash
git add argocd/config/features.yaml argocd/config/features.k3d.yaml argocd/config/features.prod.yaml argocd/onetimesecret argocd/platform/cnpg-cluster/values.yaml scripts/check-features-overlays.sh
git commit -m "$(cat <<'EOF'
feat(onetimesecret): CNPG database and features toggles

EOF
)"
```

---

### Task 5: Helm values — OTS + Valkey (shared + profile overlays)

**Files:**
- Create: `argocd/apps/onetimesecret/values.yaml`
- Create: `argocd/apps/onetimesecret/values-k3d.yaml`
- Create: `argocd/apps/onetimesecret/values-prod.yaml`

**Interfaces:**
- Consumes: Secrets `onetimesecret`, `onetimesecret-oidc`; ConfigMap `onetimesecret-config`
- Produces: Deployment `ots` + StatefulSet `valkey`; Ingress host per profile

- [ ] **Step 1: Write `values.yaml` (shared)**

Create `argocd/apps/onetimesecret/values.yaml` with this content (app-template 4.6.2). If `helm template` renames the Valkey service, fix `VALKEY_URL` host in Task 6 to match — do not invent a second Secret.

```yaml
# OneTimeSecret — Argo app-onetimesecret (ADR-028). Chart: app-template 4.6.2.
# Profile overlays: values-k3d.yaml / values-prod.yaml (Ingress host + SMTP).
defaultPodOptions:
  automountServiceAccountToken: false

controllers:
  ots:
    annotations:
      configmap.reloader.stakater.com/reload: "onetimesecret-config"
      secret.reloader.stakater.com/reload: "onetimesecret,onetimesecret-oidc"
    initContainers:
      wait-valkey:
        image:
          repository: docker.io/valkey/valkey
          tag: 8.1.11@sha256:8f836008e0986c36adf50da714c7060cf689dbb335f61fe077939d90fa650809
        command:
          - sh
          - -c
          - until valkey-cli -h onetimesecret-valkey ping | grep -q PONG; do sleep 2; done
        env:
          REDISCLI_AUTH:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: VALKEY_PASSWORD
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
          readOnlyRootFilesystem: true
    containers:
      ots:
        image:
          repository: docker.io/onetimesecret/onetimesecret
          tag: v0.26.19@sha256:eb630051046042195a1dee73367f4f02a33ab3275bdc4d77a5d2c3dba88d3f0e
        env:
          AUTHENTICATION_MODE: full
          AUTH_SSO_ENABLED: "true"
          AUTH_SSO_ONLY: "true"
          AUTH_SIGNUP: "false"
          AUTH_SIGNIN: "true"
          AUTH_ENABLED: "true"
          AUTH_EMAIL_AUTH_ENABLED: "false"
          AUTH_AUTOVERIFY: "true"
          AUTH_REQUIRED: "false"
          OIDC_TRUST_EMAIL_FOR_LINKING: "false"
          OIDC_DISPLAY_NAME: Pocket ID
          TTL_MAX_ANONYMOUS: "604800"
          RACK_ENV: production
          SSL: "true"
          SESSION_COOKIE_SECURE: "true"
          SECRET_VERIFIER_MODE: enforce
          EMAILER_MODE: smtp
          TRUSTED_PROXY_ENABLED: "true"
          TRUSTED_PROXY_MODE: depth
          TRUSTED_PROXY_DEPTH: "1"
          HOST:
            valueFrom:
              configMapKeyRef:
                name: onetimesecret-config
                key: HOST
          OIDC_ISSUER:
            valueFrom:
              configMapKeyRef:
                name: onetimesecret-config
                key: OIDC_ISSUER
          OIDC_CLIENT_ID:
            valueFrom:
              secretKeyRef:
                name: onetimesecret-oidc
                key: client_id
          OIDC_CLIENT_SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret-oidc
                key: client_secret
          SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: SECRET
          SECRET_PREVIOUS:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: SECRET_PREVIOUS
          AUTH_SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: AUTH_SECRET
          ARGON2_SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: ARGON2_SECRET
          ACCOUNT_ID_SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: ACCOUNT_ID_SECRET
          VALKEY_URL:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: VALKEY_URL
          AUTH_DATABASE_URL:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: AUTH_DATABASE_URL
          AUTH_DATABASE_URL_MIGRATIONS:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: AUTH_DATABASE_URL_MIGRATIONS
        probes:
          liveness:
            enabled: true
            custom: true
            spec:
              httpGet:
                path: /health
                port: 3000
          readiness:
            enabled: true
            custom: true
            spec:
              httpGet:
                path: /health/advanced
                port: 3000
          startup:
            enabled: true
            custom: true
            spec:
              httpGet:
                path: /health
                port: 3000
              failureThreshold: 30
              periodSeconds: 10
        resources:
          requests:
            cpu: 50m
            memory: 128Mi
          limits:
            cpu: 500m
            memory: 512Mi
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
          readOnlyRootFilesystem: true
    pod:
      securityContext:
        runAsNonRoot: true
        runAsUser: 1001
        runAsGroup: 1001
        fsGroup: 1001
        seccompProfile:
          type: RuntimeDefault

  valkey:
    type: statefulset
    annotations:
      secret.reloader.stakater.com/reload: "onetimesecret"
    containers:
      valkey:
        image:
          repository: docker.io/valkey/valkey
          tag: 8.1.11@sha256:8f836008e0986c36adf50da714c7060cf689dbb335f61fe077939d90fa650809
        command:
          - valkey-server
          - /etc/valkey/valkey.conf
        env:
          REDISCLI_AUTH:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: VALKEY_PASSWORD
        probes:
          liveness:
            enabled: true
            custom: true
            spec:
              exec:
                command: ["valkey-cli", "ping"]
          readiness:
            enabled: true
            custom: true
            spec:
              exec:
                command: ["valkey-cli", "ping"]
        resources:
          requests:
            cpu: 50m
            memory: 128Mi
          limits:
            cpu: 200m
            memory: 256Mi
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
          readOnlyRootFilesystem: false
    pod:
      securityContext:
        runAsNonRoot: true
        runAsUser: 999
        runAsGroup: 999
        fsGroup: 999
        seccompProfile:
          type: RuntimeDefault
    persistence:
      data:
        enabled: true
        type: persistentVolumeClaim
        accessMode: ReadWriteOnce
        size: 1Gi
        storageClass: local-path
        advancedMounts:
          valkey:
            valkey:
              - path: /data

service:
  ots:
    controller: ots
    type: ClusterIP
    ports:
      http:
        port: 3000
  valkey:
    controller: valkey
    type: ClusterIP
    ports:
      redis:
        port: 6379

persistence:
  valkey-conf:
    enabled: true
    type: secret
    name: onetimesecret
    defaultMode: 0400
    advancedMounts:
      valkey:
        valkey:
          - path: /etc/valkey
            items:
              - key: valkey.conf
                path: valkey.conf

ingress:
  main:
    className: tailscale
    hosts:
      - host: onetimesecret
        paths:
          - path: /
            pathType: Prefix
            service:
              identifier: ots
              port: http
    tls:
      - hosts:
          - onetimesecret
```

If app-template rejects `persistence.valkey-conf` / `advancedMounts` shape, fix against chart docs for 4.6.2 while keeping Secret name `onetimesecret` and mount path `/etc/valkey/valkey.conf`. InitContainer hostname must match the Valkey Service DNS name from `helm template`.

- [ ] **Step 2: `values-k3d.yaml`**

```yaml
ingress:
  main:
    hosts:
      - host: onetimesecret-homelab-sandbox-101
        paths:
          - path: /
            pathType: Prefix
            service:
              identifier: ots
              port: http
    tls:
      - hosts:
          - onetimesecret-homelab-sandbox-101

controllers:
  ots:
    containers:
      ots:
        env:
          SMTP_HOST: mailpit.platform-system.svc.cluster.local
          SMTP_PORT: "1025"
          SMTP_TLS: "false"
          SMTP_SSL: "false"
          SMTP_AUTH: "none"
          FROM_EMAIL: noreply@mailpit.local
          FROM_NAME: OneTimeSecret k3d
```

- [ ] **Step 3: `values-prod.yaml`**

```yaml
ingress:
  main:
    hosts:
      - host: onetimesecret
        paths:
          - path: /
            pathType: Prefix
            service:
              identifier: ots
              port: http
    tls:
      - hosts:
          - onetimesecret

controllers:
  ots:
    containers:
      ots:
        env:
          SMTP_HOST: smtp.resend.com
          SMTP_PORT: "587"
          SMTP_USERNAME: resend
          SMTP_AUTH: login
          SMTP_TLS: "true"
          SMTP_SSL: "false"
          SMTP_PASSWORD:
            valueFrom:
              secretKeyRef:
                name: onetimesecret
                key: SMTP_PASSWORD
          FROM_EMAIL: secrets@lazyorange.xyz
          FROM_NAME: OneTimeSecret
```

- [ ] **Step 4: helm template lint**

```bash
devbox run -- helm repo add bjw-s https://bjw-s-labs.github.io/helm-charts
devbox run -- helm template app-onetimesecret bjw-s/app-template --version 4.6.2 \
  -f argocd/apps/onetimesecret/values.yaml \
  -f argocd/apps/onetimesecret/values-k3d.yaml \
  -n platform-apps >/tmp/ots-k3d.yaml
devbox run -- kubectl-convert --local -f /tmp/ots-k3d.yaml >/dev/null 2>&1 || \
  docker run --rm -i ghcr.io/yannh/kubeconform:v0.6.7 < /tmp/ots-k3d.yaml
```

Expected: renders Deployment, StatefulSet, Services, Ingress, PVC; kubeconform 0 invalid (or document kubeconform invocation that passes).

- [ ] **Step 5: Optional commit**

```bash
git add argocd/apps/onetimesecret/values.yaml argocd/apps/onetimesecret/values-k3d.yaml argocd/apps/onetimesecret/values-prod.yaml
git commit -m "$(cat <<'EOF'
feat(onetimesecret): app-template values and profile overlays

EOF
)"
```

---

### Task 6: App SopsSecret `onetimesecret`

**Files:**
- Create: `argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml`

**Interfaces:**
- Produces: Secret `onetimesecret` in `platform-apps` with keys used by Task 5

- [ ] **Step 1: Generate material**

Generate independent random values for: `SECRET`, `AUTH_SECRET`, `ARGON2_SECRET`, `ACCOUNT_ID_SECRET`, `VALKEY_PASSWORD` (URL-safe hex), leave `SECRET_PREVIOUS` empty string until first rotation.

Build `VALKEY_URL=redis://:<VALKEY_PASSWORD>@onetimesecret-valkey:6379/0` unless `helm template` shows a different Service name — then use that DNS name.

Build `valkey.conf` body:

```
dir /data
appendonly yes
appendfilename onetime.aof
appendfsync everysec
maxmemory 192mb
maxmemory-policy noeviction
requirepass <VALKEY_PASSWORD>
bind 0.0.0.0
port 6379
databases 1
```

`AUTH_DATABASE_URL` / `AUTH_DATABASE_URL_MIGRATIONS`: same URI  
`postgres://onetimesecret:<role-password>@postgresql-rw.postgresql.svc:5432/onetimesecret`  
(password must match Task 4 role Secret).

`SMTP_PASSWORD`: Resend API key for prod sends (also fine on k3d if unused). Prefer a **send-only** key in the cluster Secret; do not reuse the full-access MCP key from the operator laptop if avoidable.

- [ ] **Step 2: Encrypt SopsSecret**

Shape:

```yaml
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: onetimesecret
  namespace: platform-apps
  annotations:
    argocd.argoproj.io/sync-options: Replace=true
spec:
  secretTemplates:
    - name: onetimesecret
      stringData:
        SECRET: "..."
        SECRET_PREVIOUS: ""
        AUTH_SECRET: "..."
        ARGON2_SECRET: "..."
        ACCOUNT_ID_SECRET: "..."
        VALKEY_PASSWORD: "..."
        VALKEY_URL: "..."
        valkey.conf: |
          ...
        AUTH_DATABASE_URL: "..."
        AUTH_DATABASE_URL_MIGRATIONS: "..."
        SMTP_PASSWORD: "..."
```

Encrypt with `sops -e -i` using the repo age key pattern from sibling files.

- [ ] **Step 3: Optional commit** (encrypted file only)

```bash
git add argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml
git commit -m "$(cat <<'EOF'
feat(onetimesecret): add encrypted app SopsSecret

EOF
)"
```

---

### Task 7: Terraform — ConfigMap, OIDC, examples/complete, NetworkPolicy

**Files:**
- Create: `terraform/onetimesecret.tf`
- Modify: `terraform/variables.tf`
- Modify: `terraform/pocketid-oidc.tf`
- Modify: `terraform/network-policies.tf`
- Modify: `examples/complete/main.tf`, `examples/complete/variables.tf`, `examples/complete/README.md`
- Modify: `.env.example` only if a new operator-facing var is required (prefer TF var / SopsSecret for Resend; no new gitignored secret in `.env` unless MCP-only)

**Interfaces:**
- Consumes: `var.onetimesecret_enabled`, `var.pocketid_oidc_enabled`, `local.ts_suffix`, `local.pocket_id_app_url`, `kubernetes_namespace_v1.platform_apps`
- Produces: ConfigMap `onetimesecret-config`, Pocket ID group/client, Secret `onetimesecret-oidc`

- [ ] **Step 1: Variable**

```hcl
variable "onetimesecret_enabled" {
  description = "Enable OneTimeSecret TF objects (ConfigMap onetimesecret-config, OIDC client/secret) in platform-apps"
  type        = bool
  default     = false
}
```

- [ ] **Step 2: `terraform/onetimesecret.tf`**

```hcl
locals {
  onetimesecret_ts_host = "onetimesecret${local.ts_suffix}"
  onetimesecret_host    = "${local.onetimesecret_ts_host}.${var.tailnet_network_name}.ts.net"
  onetimesecret_url     = "https://${local.onetimesecret_host}"
}

resource "kubernetes_config_map_v1" "onetimesecret_config" {
  count = var.onetimesecret_enabled ? 1 : 0

  metadata {
    name      = "onetimesecret-config"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    HOST        = local.onetimesecret_host
    OIDC_ISSUER = local.pocket_id_app_url
  }
}
```

No TF Ingress. Format with `terraform fmt` on the new `.tf` files only (avoid formatting encrypted tfvars).

- [ ] **Step 3: Pocket ID**

Mirror Backstage pattern in `terraform/pocketid-oidc.tf`:

- `pocketid_group.onetimesecret_users` name `onetimesecret-users`
- `pocketid_client.onetimesecret` `client_id = "onetimesecret"`, confidential + PKCE, `allowed_user_groups`, callback `"${local.onetimesecret_url}/auth/sso/oidc/callback"`
- `kubernetes_secret_v1.onetimesecret_oidc` keys `client_id` / `client_secret` in `platform-apps`
- `count = var.pocketid_oidc_enabled && var.onetimesecret_enabled ? 1 : 0`

- [ ] **Step 4: NetworkPolicy** (when `network_policies_enabled`)

Allow `tailscale-system` → TCP 3000 to pods with `app.kubernetes.io/instance=app-onetimesecret` (match labels from helm template). Valkey stays ClusterIP in-namespace (default allow within ns on current CNI story; document only).

- [ ] **Step 5: examples/complete**

Wire `onetimesecret_enabled = true` (or var default true in complete module). Pass through `main.tf` to the module. Document in README table.

- [ ] **Step 6: Validate (offline)**

```bash
devbox run -- terraform -chdir=examples/complete fmt -check -recursive || true
devbox run -- terraform -chdir=examples/complete validate
```

Expected: validate succeeds after init (local backend). Live `apply` against k3d is **Task 8** (required), not optional.

- [ ] **Step 7: Optional commit**

```bash
git add terraform/onetimesecret.tf terraform/variables.tf terraform/pocketid-oidc.tf terraform/network-policies.tf examples/complete/
git commit -m "$(cat <<'EOF'
feat(onetimesecret): TF ConfigMap and Pocket ID OIDC

EOF
)"
```

---

### Task 8: REQUIRED — live test on local k3d + TODO

**Merge gate:** This task is **required**. Skipping it fails the plan. Record evidence in `artifacts/onetimesecret-k3d-verify.md` (gitignored `artifacts/` is fine; paste the same checklist into the PR description if the directory is not kept).

**Files:**
- Create: `artifacts/onetimesecret-k3d-verify.md` (or PR body checklist — do not commit secrets/OTP)
- Modify: `TODO.md` (check off OneTimeSecret **only after** Steps 1–7 pass)

**Interfaces:**
- Consumes: Tasks 1–7 on the branch the cluster tracks; kubecontext `k3d-homelab-sandbox` (or current `just k3d-env` context)
- Produces: written pass/fail for status, share/reveal, SMTP-or-waive, SSO, Reloader

- [ ] **Step 1: Preconditions (required)**

```bash
docker info >/dev/null
devbox run -- just k3d-up   # if cluster missing
eval "$(devbox run -- just k3d-env)"
kubectl config current-context
kubectl get nodes
```

Expected: context is the k3d cluster; node(s) Ready. **Stop** if Docker/k3d is unavailable — do not claim Task 8 passed offline.

- [ ] **Step 2: Terraform apply via `examples/complete` (required)**

```bash
# ensure onetimesecret_enabled=true (examples/complete default after Task 7)
devbox run -- terraform -chdir=examples/complete apply
```

Apply so ConfigMap `onetimesecret-config` + Secret `onetimesecret-oidc` exist in `platform-apps` **before** relying on Argo app health. Follow [examples/complete/README.md](../../../examples/complete/README.md) order (CRDs / root app flags) if this is a fresh provision. Never `terraform -chdir=terraform apply` against k3d.

Expected: apply succeeds; `kubectl -n platform-apps get cm onetimesecret-config secret onetimesecret-oidc` shows both.

- [ ] **Step 3: Argo sync / wait (required)**

```bash
kubectl -n argocd get app app-onetimesecret-database app-onetimesecret-secrets app-onetimesecret
kubectl -n platform-apps get deploy,sts,svc,ingress -l app.kubernetes.io/instance=app-onetimesecret
kubectl -n platform-apps rollout status deploy -l app.kubernetes.io/instance=app-onetimesecret --timeout=5m
kubectl -n platform-apps rollout status sts -l app.kubernetes.io/instance=app-onetimesecret --timeout=5m
```

Expected: Applications Synced/Healthy (or progressing then Healthy); OTS Deployment and Valkey StatefulSet Ready.

- [ ] **Step 4: API smoke — status + one-time share/reveal (required)**

```bash
OTS_POD=$(kubectl -n platform-apps get pod -l app.kubernetes.io/controller=ots -o jsonpath='{.items[0].metadata.name}')
kubectl -n platform-apps exec "$OTS_POD" -c ots -- wget -qO- http://127.0.0.1:3000/api/v1/status
# Share then reveal (adjust form fields if upstream differs):
kubectl -n platform-apps exec "$OTS_POD" -c ots -- wget -qO- \
  --post-data='secret=k3d-ots-smoke' \
  http://127.0.0.1:3000/api/v1/share
# Use secret_key from JSON:
kubectl -n platform-apps exec "$OTS_POD" -c ots -- wget -qO- \
  --post-data='' \
  "http://127.0.0.1:3000/api/v1/secret/<secret_key>"
# Second reveal must 404
```

Expected: `{"status":"nominal"}`; first reveal returns the secret; second reveal **404**. Record commands + truncated output in the evidence file (no payload secrets beyond the smoke string).

- [ ] **Step 5: Mailpit SMTP path (required attempt)**

With `mailpit_enabled=true`, confirm OTS SMTP env points at Mailpit (`SMTP_HOST=mailpit.platform-system.svc.cluster.local`). Prefer triggering one outbound mail (colonel/verify or app mail test). Confirm a message appears in Mailpit (`devbox run just mailpit-otp` patterns or Mailpit HTTP API on the catcher).

If no mail-sending UI path is reachable without extra setup, write in evidence: `SMTP configured; mail not exercised — reason: …` and get owner waive. Silent skip is **not** allowed.

- [ ] **Step 6: Pocket ID SSO (required)**

1. Ensure a Pocket ID user is in group `onetimesecret-users` with **email verified**.
2. Open `https://onetimesecret-<env>.<tailnet>.ts.net` (k3d host from `values-k3d.yaml`, e.g. `onetimesecret-homelab-sandbox-101`).
3. Sign in via Pocket ID SSO.

Expected: callback succeeds; OTS account exists; no `auth_error` on sign-in. Browser check may run on the tailnet worker per [docs/testing/ui-checks.md](../../testing/ui-checks.md). Record pass/fail in evidence.

- [ ] **Step 7: Reloader spot-check (required)**

```bash
kubectl -n platform-apps annotate configmap onetimesecret-config \
  force-reload="$(date +%s)" --overwrite
kubectl -n platform-apps rollout status deploy -l app.kubernetes.io/instance=app-onetimesecret --timeout=3m
```

Expected: OTS pod restarts (new generation / Reloader annotation). Note age of pod before/after in evidence.

- [ ] **Step 8: Evidence file**

Write `artifacts/onetimesecret-k3d-verify.md` with: date, kubecontext, Step 1–7 results (PASS/FAIL/WAIVED), and any waivers. Do not commit OTP, age keys, or Secret values.

- [ ] **Step 9: TODO.md** (only after Steps 1–7 PASS or owner-waived)

Mark the OneTimeSecret checkbox done; leave “Deploy Redis via ArgoCD” unchecked.

- [ ] **Step 10: Optional commit**

```bash
git add TODO.md
git commit -m "$(cat <<'EOF'
docs(todo): mark OneTimeSecret deployed after k3d verify

EOF
)"
```

---

## Self-review (plan vs spec)

| Spec item | Task |
| --- | --- |
| ADR-026 layered `valueFiles` | Tasks 1–2, 3 |
| ADR-028 Q6–Q12 + reopenings | Task 3 (docs), 4–7 (code) |
| `platform-apps` | Tasks 4–7 |
| Chart Ingress + profile hosts | Task 5 |
| TF `onetimesecret-config` | Task 7 |
| Resend + Mailpit | Tasks 5–6 |
| One Secret + Reloader | Tasks 5–6, 8 |
| k3d + prod overlays on | Task 4 |
| Homepage Tools | Task 4 |
| **Required local k3d live test** | **Task 8 (merge gate)** |

Spec coverage mapped above. Identifiers locked: controllers `ots` / `valkey`, services `ots` / `valkey`, Secret/ConfigMap names as Global Constraints. If `helm template` shows a different Valkey Service name, update initContainer `-h` and Task 6 `VALKEY_URL` in the same PR. Plan is not complete until Task 8 evidence exists.
