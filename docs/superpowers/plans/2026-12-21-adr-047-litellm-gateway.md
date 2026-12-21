# ADR-047 LiteLLM gateway Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> (or superpowers:subagent-driven-development) to implement this plan task by
> task. Repo skills: `adding-an-app`, `changing-app-secrets`,
> `testing-app-changes`, `committing-and-pushing`, `terraform-skill`,
> `ponytail-review`. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** LiteLLM in `platform-apps` via Argo CD (official chart), CNPG
database, ESO Secrets, Pocket ID SSO, three in-pod MCP upstreams and a
Terraform Tailscale Ingress; on for `examples/complete` / k3d, off in prod;
proven on the k3d sandbox.

**Architecture:** Two Argo rows (`app-litellm-database` wave 5,
`app-litellm` wave 10) copied from One-Time Secret; non-app-template chart
handled the Forgejo way (Terraform owns ConfigMap `litellm-public` and the
Ingress). MCP upstreams are `extraContainers` on loopback.

**Tech Stack:** LiteLLM chart `litellm-helm` `1.110.4` (OCI
`ghcr.io/berriai`), image `ghcr.io/berriai/litellm:v1.113.0@sha256:fa0193a7d76e0c23df25d7dc1012724a18e833267242572001a7b470f4e1c982`,
`node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400`,
`argocd-mcp@0.9.0`, `@hexsleeves/tailscale-mcp-server@1.3.4`, Terraform
(`trozz/pocketid`, `hashicorp/kubernetes`), ESO + eso-sops-provider, SOPS
3.11, gomplate.

**Spec:** [2026-12-21-adr-047-litellm-gateway-design.md](../specs/2026-12-21-adr-047-litellm-gateway-design.md)
(read its R1–R10 table and environment inventory first).
**Decision record:** [ADR-047](../../decisions/ADR-047-litellm-gateway.md).

## Global Constraints

- One PR from `feat/adr-047-litellm-gateway`. No merge without the owner's
  explicit approval. ADR-047 text and status stay as they are.
- Never print, echo, paste or commit a plaintext secret value. Owner-supplied
  values come in through `read -rs` + stdin (`changing-app-secrets`). The
  POC `.env` is the owner's; do not read it.
- Prod stays off: no change to `argocd/config/features.prod.yaml`, prod
  tfvars or `scripts/check-verdaccio.sh` row count.
- Never hard-code a tailnet, base domain or worker suffix under `argocd/`
  (ADR-035). Hosts come from Terraform locals.
- `examples/complete/main.tf`: literal `litellm_enabled = true`; no new
  `variable` block under `examples/` (spec Q2 picks the option that needs none).
- Every Terraform resource `count`-gated; namespace reference
  `kubernetes_namespace_v1.platform_apps.metadata[0].name`.
- Commits: Conventional Commits, subject ≤ 100 chars. A docs-only commit ends
  with ` [skip ci]`; code commits do not. Push to both remotes `github` and
  `origin`.
- Open questions Q1–Q4 (spec): build on the recommended option; list all four
  in the PR description.

## Review Focus

1. Secret `litellm` must not be read by any object outside `litellm*`, and
   the `litellm` container must not receive `TAILSCALE_API_KEY` or
   `ARGOCD_API_TOKEN`.
2. Reloader annotations must list exactly the rendered set: Secrets
   `litellm,litellm-oidc`; ConfigMaps `litellm-config,litellm-public`.
3. No `DATABASE_HOST` / `DATABASE_USERNAME` / `DATABASE_PASSWORD` in the
   render; `DATABASE_URL` only from Secret `litellm`.
4. The render has no Job (migration Job off, R5) and no `litellm-masterkey`
   Secret (R7).
5. Sidecars bind `127.0.0.1`; no Service or container port exposes 3000/3001.
6. Pocket ID objects gated on `var.pocketid_oidc_enabled && var.litellm_enabled`;
   group `depends_on` `pocketid_group.immich_users`.

---

### Task 1: Argo rows, overlays and CI allowlists

**Files:**
- Modify: `argocd/config/features.yaml` (two rows after `app-onetimesecret`)
- Modify: `argocd/config/features.k3d.yaml` (enable both)
- Modify: `scripts/check-features-overlays.sh` (allowlists + filters)

**Interfaces:**
- Produces: rows `app-litellm-database`, `app-litellm`.

- [x] **Step 1: Add the rows** (base `enabled: "false"`):

```yaml
# LiteLLM gateway (ADR-047). CNPG Database CR + role ExternalSecret; wave 5.
- name: app-litellm-database
  enabled: "false"
  autoSync: "true"
  sourceKind: directory
  sourcePath: argocd/litellm
  esoSourcePath: argocd/litellm/eso
  namespace: postgresql
  createNamespace: "false"
  wave: "5"

# LiteLLM (ADR-047). Official chart, not app-template: no global.tsSuffix, so
# Terraform owns ConfigMap litellm-public and the Tailscale Ingress
# (terraform/litellm.tf), as Forgejo (ADR-043). chartRepo has no oci://
# prefix (Argo OCI probe, as the ARC rows). Wave 10: after Pocket ID.
- name: app-litellm
  enabled: "false"
  autoSync: "true"
  sourceKind: helm
  chartRepo: ghcr.io/berriai
  chart: litellm-helm
  chartVersion: "1.110.4"
  valuesPath: argocd/apps/litellm
  valueFile: values.yaml
  secretsPath: argocd/apps/litellm/secrets
  esoSecretsPath: argocd/apps/litellm/externalsecrets
  namespace: platform-apps
  createNamespace: "false"
  wave: "10"
```

- [x] **Step 2: k3d overlay** — append `{name: app-litellm-database, enabled: "true"}`
  and `{name: app-litellm, enabled: "true"}` (no `valueFiles`).
- [x] **Step 3: Run** `mise exec -- bash scripts/check-features-overlays.sh` —
  expect FAIL naming the two new rows.
- [x] **Step 4: Allowlists.** In every `allowed.json` / `prod-allowed.json` /
  `_prod_allowed` list that compares against `master` (`--against`), add
  `"app-litellm-database", "app-litellm"`, and add
  `and .name != "app-litellm-database" and .name != "app-litellm"` to each
  matching `select(...)` filter next to them (lines ~261–264, ~499–563,
  ~754–755 today). Leave the base-vs-overlay block alone.
- [x] **Step 5: Run** the script again — expect `ok`. Run
  `mise exec -- kustomize build argocd/profiles/k3d >/dev/null`.

### Task 2: CNPG database, role, ExternalSecrets, templates

**Files:**
- Create: `argocd/litellm/postgresql-database.yaml`
- Create: `argocd/litellm/eso/postgresql-database.yaml` (byte-identical copy)
- Create: `argocd/litellm/eso/externalsecret-postgresql-litellm-role.yaml`
- Create: `argocd/litellm/eso/kustomization.yaml`
- Create: `argocd/litellm/sopssecret-postgresql-litellm-role.yaml.example`
- Create: `argocd/apps/litellm/secrets/sopssecret-litellm.yaml.example`
- Create: `argocd/apps/litellm/externalsecrets/externalsecret-litellm.yaml`
- Create: `argocd/apps/litellm/externalsecrets/kustomization.yaml`
- Modify: `argocd/platform/cnpg-cluster/values.yaml` (role `litellm`, spec Q4)
- Modify: `scripts/check-eso-sops.sh` (add `litellm` to the `for app in …` drift loop)

- [x] **Step 1: Copy** the four `argocd/onetimesecret/**` files and
  `argocd/apps/onetimesecret/externalsecrets/*`, renaming
  `onetimesecret` → `litellm`. Database: no `extensions` block.
  ExternalSecrets keep `refreshInterval: 1h`, `Replace=true`,
  `creationPolicy: Owner`; keys `postgresql/postgresql-litellm-role` and
  `platform-apps/litellm`.
- [x] **Step 2: Role entry** after `forgejo` in `cluster.roles`
  (`ensure: present, login: true, inherit: true, connectionLimit: -1,
  passwordSecret.name: postgresql-litellm-role`). Add `litellm` to the
  comment listing Database CRs under `argocd/*/`.
- [x] **Step 3: App template** `sopssecret-litellm.yaml.example` (header
  comment as OTS; `Replace=true` annotation):

```yaml
{{- $pw := tmpl.Exec "password" "litellm" -}}
{{- $db := print "postgresql://litellm:" $pw "@postgresql-rw.postgresql.svc:5432/litellm" -}}
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: litellm
  namespace: platform-apps
  annotations:
    argocd.argoproj.io/sync-options: Replace=true
spec:
  secretTemplates:
    - name: litellm
      stringData:
        LITELLM_MASTER_KEY: 'sk-{{ template "hexsecret" "litellm-master" }}'
        DATABASE_URL: '{{ getenv "LITELLM_DATABASE_URI" $db | strings.ReplaceAll "'" "''" }}'
        UI_PASSWORD: '{{ template "password" "litellm-ui" }}'
        TAILSCALE_MCP_BEARER_TOKEN: '{{ template "hexsecret" "litellm-tailscale-mcp" }}'
        ARGOCD_MCP_INBOUND_TOKEN: '{{ template "hexsecret" "litellm-argocd-mcp" }}'
        GROQ_API_KEY: '{{ template "user" "GROQ_API_KEY" }}'
        CLOUDFLARE_API_KEY: '{{ template "user" "CLOUDFLARE_API_KEY" }}'
        CLOUDFLARE_ACCOUNT_ID: '{{ template "user" "CLOUDFLARE_ACCOUNT_ID" }}'
        GEMINI_API_KEY: '{{ template "user" "GEMINI_API_KEY" }}'
        OPENROUTER_API_KEY: '{{ template "user" "OPENROUTER_API_KEY" }}'
        ZAI_API_KEY: '{{ template "user" "ZAI_API_KEY" }}'
        ENTRIM_API_KEY: '{{ template "user" "ENTRIM_API_KEY" }}'
        TAILSCALE_API_KEY: '{{ template "user" "TAILSCALE_API_KEY" }}'
        ARGOCD_API_TOKEN: '{{ template "user" "ARGOCD_API_TOKEN" }}'
        PROXY_ADMIN_ID: '{{ template "user" "LITELLM_PROXY_ADMIN_ID" }}'
```

- [x] **Step 4: Role template** = OTS role template renamed, `username: litellm`,
  `password: '{{ template "password" "litellm" }}'` (same id as the URI).
- [x] **Step 5: Run** `mise exec -- bash scripts/check-secret-templates.sh`,
  `kustomize build argocd/litellm/eso` and `argocd/apps/litellm/externalsecrets`.

### Task 3: Encrypted sandbox sources (spec R8, Q1)

**Files:**
- Create: `examples/complete/secrets/sopssecret-litellm.enc.yaml`
- Create: `examples/complete/secrets/sopssecret-postgresql-litellm-role.enc.yaml`
- Modify: `examples/complete/secrets/README.md` (one sentence: `sopssecret-litellm.enc.yaml`
  may hold owner-set sandbox-only third-party keys, spec Q1 A)
- Modify: `scripts/check-dummy-secrets.sh` (count 20 → 22; add
  `LITELLM_MASTER_KEY|UI_PASSWORD|[A-Z_]*_API_KEY|ARGOCD_API_TOKEN` to the
  plaintext-field regex; `DATABASE_URL` and `password` are already there)

- [x] **Step 1: Render both in one run** (one `SECRETS_SEED`, so role and URI
  share the password). Owner-supplied keys: if the owner is present, they
  `read -rs` + `export` each key in this shell first; otherwise they stay
  empty and the owner fills them in Step 3. Never put a value on argv.

```bash
mise exec -- bash -c '
set -euo pipefail; umask 077
tmp=$(mktemp -d); trap "rm -rf \"$tmp\"" EXIT
export SECRETS_SEED=$(openssl rand -hex 32)
for tpl in argocd/apps/litellm/secrets/sopssecret-litellm.yaml.example \
           argocd/litellm/sopssecret-postgresql-litellm-role.yaml.example; do
  out=examples/complete/secrets/$(basename "${tpl%.yaml.example}").enc.yaml
  test ! -e "$out"
  gomplate -t lib=scripts/secrets-init.lib.tmpl -f "$tpl" >"$tmp/plain.yaml"
  sops --config examples/complete/secrets/.sops.yaml --filename-override "$out" \
    -e "$tmp/plain.yaml" >"$out"
  echo "created $out"
done'
```

- [x] **Step 2: Verify without printing values:** decoded role password ==
  password inside `DATABASE_URL` (compare in a subshell, print only
  `match`/`mismatch`); every `stringData` value starts with `ENC[`.
- [x] **Step 3: Owner values.** Post `STATUS: WAITING ON OWNER` naming the
  keys (`GROQ_API_KEY`, `CLOUDFLARE_API_KEY`, `CLOUDFLARE_ACCOUNT_ID`,
  `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `ZAI_API_KEY`, `ENTRIM_API_KEY`,
  `TAILSCALE_API_KEY`, `ARGOCD_API_TOKEN` = sandbox `cursor-mcp`,
  `PROXY_ADMIN_ID` = owner's sandbox Pocket ID `sub`) and the command per key:

```bash
read -rs VAL && export VAL
yq -n -o=json 'strenv(VAL)' | mise exec -- sops --config examples/complete/secrets/.sops.yaml \
  set --value-stdin examples/complete/secrets/sopssecret-litellm.enc.yaml \
  '["spec"]["secretTemplates"][0]["stringData"]["<KEY>"]'
unset VAL
```

  Do not block Tasks 4–8 on it. Entrim credit expires ~2026-12-24 (D7).
- [x] **Step 4: Run** `bash scripts/check-dummy-secrets.sh` and
  `bash scripts/check-eso-sops.sh` — expect `ok`.

### Task 4: Chart values (`argocd/apps/litellm/values.yaml`)

**Files:**
- Create: `argocd/apps/litellm/values.yaml`
- Create: `scripts/check-litellm.sh` (render assertions; Forgejo has
  `scripts/check-forgejo.sh` — copy its shape)

**Interfaces:**
- Consumes: Secrets `litellm`, `litellm-oidc`; ConfigMap `litellm-public`.
- Produces: Deployment/Service/ServiceAccount `litellm`, ConfigMap `litellm-config`.

- [x] **Step 1: Write the failing check** `scripts/check-litellm.sh`: pull
  the chart (`helm template app-litellm oci://ghcr.io/berriai/litellm-helm
  --version 1.110.4 -n platform-apps -f argocd/apps/litellm/values.yaml`)
  and assert Review Focus 1–5 with `yq`: kinds are only Deployment,
  Service, ServiceAccount, ConfigMap; every `metadata.name` is `litellm` or
  `litellm-*`; Deployment annotations equal the spec Reloader strings; the
  enumerated `secretKeyRef`/`configMapRef`/`configMap` names (recipe in
  `changing-app-secrets`) equal those sets; no env named `DATABASE_HOST`,
  `DATABASE_USERNAME`, `DATABASE_PASSWORD`; container `litellm` has no
  `TAILSCALE_API_KEY`/`ARGOCD_API_TOKEN`; image is the pinned digest;
  `config.yaml` parses and has `model_list` 6 entries, `num_retries: 5`,
  `max_budget: 10`, three `mcp_servers`, `ui_access_mode: admin_only`, and
  no `disable_env_credential_login`. Run it — expect FAIL (no values file).
- [x] **Step 2: Write values** (header comment: ADR-047, chart, R-refs):

```yaml
fullnameOverride: litellm
replicaCount: 1
image:
  repository: ghcr.io/berriai/litellm
  tag: v1.113.0@sha256:fa0193a7d76e0c23df25d7dc1012724a18e833267242572001a7b470f4e1c982
  pullPolicy: IfNotPresent
serviceAccount: {create: true, automount: false, name: litellm}
deploymentAnnotations:
  secret.reloader.stakater.com/reload: "litellm,litellm-oidc"
  configmap.reloader.stakater.com/reload: "litellm-config,litellm-public"
masterkeySecretName: litellm
masterkeySecretKey: LITELLM_MASTER_KEY
db: {useExisting: false, deployStandalone: false}
migrationJob: {enabled: false}      # R5: PreSync hook would block on the ESO Secret
ingress: {enabled: false}           # R3: Terraform owns the Tailscale Ingress
environmentConfigMaps: [litellm-public]
envVars:
  UI_USERNAME: admin
  GENERIC_SCOPE: "openid profile email"
  GENERIC_USER_ID_ATTRIBUTE: sub
extraEnvVars:
  # one entry per key: name: <KEY>, valueFrom.secretKeyRef {name: litellm, key: <KEY>}
  # LITELLM_MASTER_KEY DATABASE_URL UI_PASSWORD GROQ_API_KEY CLOUDFLARE_API_KEY
  # CLOUDFLARE_ACCOUNT_ID GEMINI_API_KEY OPENROUTER_API_KEY ZAI_API_KEY ENTRIM_API_KEY
  # TAILSCALE_MCP_BEARER_TOKEN ARGOCD_MCP_INBOUND_TOKEN PROXY_ADMIN_ID
  # plus GENERIC_CLIENT_ID / GENERIC_CLIENT_SECRET from litellm-oidc client_id / client_secret
securityContext:
  allowPrivilegeEscalation: false
  capabilities: {drop: [ALL]}
resources:
  requests: {cpu: 100m, memory: 512Mi}
  limits: {cpu: "1", memory: 1536Mi}
proxy_config: {}   # spec "config.yaml": model_list, litellm_settings, router_settings,
                   # general_settings, mcp_servers — copy from the ADR example
```

  Write `extraEnvVars` and `proxy_config` out in full (no comments standing
  in for content).
- [x] **Step 3: Sidecars** under `extraContainers` (two entries, spec
  environment inventory): image `node:22-alpine@sha256:83d923b3…6400`,
  `command: [sh, -c, "exec npx -y <pkg>@<ver> …"]` as the spec, env as the
  spec (secrets by `secretKeyRef` to `litellm`), `HOME: /home/node`,
  `npm_config_cache: /home/node/.npm`; `securityContext` `runAsNonRoot:
  true`, `runAsUser: 1000`, `runAsGroup: 1000`, `allowPrivilegeEscalation:
  false`, `readOnlyRootFilesystem: true`, drop ALL; mounts per container
  `/home/node/.npm` and `/tmp` from `volumes` emptyDirs
  (`tailscale-mcp-npm`, `tailscale-mcp-tmp`, `argocd-mcp-npm`,
  `argocd-mcp-tmp`, `sizeLimit: 500Mi`); no `ports`; probes are `exec`
  (`nc -z 127.0.0.1 <port>`) because loopback is not reachable by kubelet:
  `startupProbe` `failureThreshold: 30`, `periodSeconds: 10`, then
  liveness `periodSeconds: 30`. Resources `requests {cpu: 20m, memory: 96Mi}`,
  `limits {cpu: 300m, memory: 384Mi}`.
- [x] **Step 4: Run** `bash scripts/check-litellm.sh` — expect `ok`. Fix the
  values, never the assertions, unless an assertion contradicts the spec.

### Task 5: Terraform — variable, ConfigMap, Ingress, Homepage, NetworkPolicy

**Files:**
- Modify: `terraform/variables.tf` (after `forgejo_*`)
- Create: `terraform/litellm.tf`
- Modify: `terraform/locals.tf` (`homepage_annotations.litellm`)
- Modify: `terraform/network-policies.tf`
- Modify: `scripts/check-homepage-tf.sh` (three `grep -q` lines like Forgejo)

- [x] **Step 1: Failing check.** Add to `check-homepage-tf.sh`:
  `merge(local.tailscale_ingress_annotations, local.homepage_annotations\["litellm"\])`
  in `terraform/litellm.tf`, `litellm\${local.ts_suffix}` and
  `app.kubernetes.io/instance=app-litellm` in `terraform/locals.tf`. Run — FAIL.
- [x] **Step 2: Variable:**

```hcl
# LiteLLM (ADR-047) — TF owns ConfigMap litellm-public, the Tailscale Ingress,
# the Pocket ID group/client and Secret/litellm-oidc in platform-apps (ADR-019).
# The workload is the Argo app app-litellm.
variable "litellm_enabled" {
  description = "Enable LiteLLM TF objects (ConfigMap litellm-public, Tailscale Ingress, OIDC group/client/Secret in platform-apps). The workload is the Argo app app-litellm."
  type        = bool
  default     = false
}
```

- [x] **Step 3: `terraform/litellm.tf`** — copy `terraform/forgejo.tf`'s
  header, locals, ConfigMap and Ingress (drop S3). Locals:
  `litellm_ts_host = "litellm${local.ts_suffix}"`, `litellm_fqdn`,
  `litellm_url`, `litellm_service = "litellm"`, `litellm_port = 4000`.
  ConfigMap `litellm-public` (`count = var.argocd_enabled && var.litellm_enabled ? 1 : 0`):

```hcl
  data = {
    PROXY_BASE_URL                 = local.litellm_url
    GENERIC_AUTHORIZATION_ENDPOINT = "${local.pocket_id_app_url}/authorize"
    GENERIC_TOKEN_ENDPOINT         = "${local.pocket_id_app_url}/api/oidc/token"
    GENERIC_USERINFO_ENDPOINT      = "${local.pocket_id_app_url}/api/oidc/userinfo"
  }
```

  Ingress `litellm` (`count` adds `&& var.tailscale_operator_enabled`),
  `tls.hosts = [local.litellm_ts_host]`, backend `litellm:4000`,
  `depends_on = [kubernetes_config_map_v1.litellm_public]`.
- [x] **Step 4: Homepage local** `litellm = { … }` (spec Terraform section)
  and NetworkPolicy `litellm_allow_ingress` copied from `forgejo_allow_ingress`
  (selector `app.kubernetes.io/instance = "app-litellm"`,
  `app.kubernetes.io/name = "litellm"`, port `local.litellm_port`).
- [x] **Step 5: Run** `bash scripts/check-homepage-tf.sh`,
  `mise exec -- terraform -chdir=terraform fmt -check -recursive`,
  `init -backend=false`, `validate`.

### Task 6: Pocket ID group, client, Secret

**Files:**
- Modify: `terraform/pocketid-oidc.tf` (after the Forgejo block)

- [x] **Step 1: Write** the three resources from the spec "Pocket ID"
  section. Comments: confidential client (D15); membership of
  `litellm-admins` is the sign-in gate; admin role is `PROXY_ADMIN_ID`;
  ADR-005 exception for the Secret (same as `forgejo-oidc`).
- [x] **Step 2: Run** `validate` and `bash scripts/check-terraform-module.sh`.
  Grep that every new `count` contains `var.litellm_enabled` and
  `var.pocketid_oidc_enabled`.

### Task 7: Examples and docs touchpoints

**Files:**
- Modify: `examples/complete/main.tf` (`litellm_enabled = true` after the Forgejo block, comment: workload is Argo `app-litellm`, k3d overlay)
- Modify: `examples/complete/README.md` ("Ready defaults" row like Forgejo)
- Modify: `.agents/skills/setup-cluster/apps.md` (row: LiteLLM, on, `litellm_enabled`, `app-litellm`, `app-litellm-database`, needs provider/Tailscale/Argo keys)
- Modify: `scripts/secrets-init.sh` header (`LITELLM_DATABASE_URI`)
- Modify: `scripts/test-secrets-init.sh` (19 → 21 in `creates_and_decrypts_*` and `created 21, skipped 0`; add a check that role password == `DATABASE_URL` password like Pocket ID)
- Modify: `docs/sops-age-secrets.md` (contract rows `litellm` (`platform-apps`) with every key, `app-litellm`; add `litellm` to the `postgresql-{…}-role` row; `LITELLM_DATABASE_URI` in the override list)
- Modify: `docs/oidc-pocket-id.md` (step like Forgejo item 10: group `litellm-admins`, client `litellm`, `Secret/litellm-oidc`, callback `{litellm URL}/sso/callback`, `PROXY_ADMIN_ID`)
- Modify: `docs/testing/ui-checks.md` (row: `/ui` → Pocket ID; member lands as admin; non-member refused by Pocket ID)
- Modify: `TODO.md` (item: deploy LiteLLM gateway, ADR-047, k3d first, prod off; follow-ups: `disable_env_credential_login: true` after SSO proof, Valkey before replicas, Hermes → cluster gateway, quota monitoring D10)

- [x] **Step 1: Make the edits.** Root `README.md` app list: add LiteLLM
  only if the sentence lists every optional app.
- [x] **Step 2: Run** `mise exec -- bash scripts/test-secrets-init.sh`,
  `go test ./scripts/check-setup-cluster-skill/...` (from its module dir),
  and the full static loop from `testing-app-changes` step 1.

### Task 8: Self-review and Terraform review

- [x] **Step 1: Shared-namespace checklist** (`docs/agents/shared-namespaces.md`)
  on the render + Terraform; record each bullet as pass in the PR
  description: names `litellm*` only; `createNamespace: "false"` and SA
  `litellm`; no name clash with an existing app key; namespace only from
  `terraform/namespaces.tf`; no CRDs/operators; no Role/ClusterRole (chart
  renders none with these values).
- [x] **Step 2: `terraform-skill`** on the Terraform diff, at least twice;
  fix every finding after each run until a run reports nothing new.
- [x] **Step 3: `ponytail-review`** on the full diff; fix Must-fix.
- [x] **Step 4: Commit** in logical commits (rows + DB; secrets; values +
  check; Terraform; docs). Push to `github` and `origin`. Wait for CI green
  on the head before asking for review (`committing-and-pushing`).

### Task 9: Sandbox setup (testing-app-changes steps 2–5)

- [ ] **Step 1: Locate** sandbox, state checkout (highest serial), `ENV`
  (expect `homelab-sandbox-105`), root revision. Root on someone else's
  branch → stop and coordinate.
- [ ] **Step 2: Baseline** apps, Ingress hosts, `kubectl -n tailscale-system get pods | grep '^ts-'`.
- [ ] **Step 3: Overrides** in the state checkout (gitignored), one file:

```hcl
# examples/complete/litellm_test_override.tf — test only; reset after merge
module "k8s" {
  argocd_code_revision = "feat/adr-047-litellm-gateway"
  secrets_repo_branch  = "feat/adr-047-litellm-gateway"
}
```

  Check every other `*_override.tf` agrees. The state checkout also needs
  this branch's Terraform code (Terraform change): ask the owner before
  switching it if it has local work.
- [ ] **Step 4: Certificate budget (D15).** Plan, then confirm: exactly one
  new `kubernetes_ingress_v1` (`litellm`), no Ingress/Namespace/`ts-*`
  replaced or destroyed, no hostname or `tsSuffix` change. Expected adds:
  ConfigMap, Ingress, Pocket ID group + client, Secret, (NetworkPolicy only
  if `network_policies_enabled`), plus the `root` change. Record the counts.
  Anything else → STOP and ask.
- [ ] **Step 5: Apply**, hard-refresh `root`, wait for `app-litellm-database`
  then `app-litellm` Synced/Healthy.
- [ ] **Step 6: Verify the discovery document** endpoints match
  `litellm-public` (`curl -s <pocket-id>/.well-known/openid-configuration | jq
  '.authorization_endpoint,.token_endpoint,.userinfo_endpoint'`). Mismatch →
  fix `terraform/litellm.tf`, push, re-plan.

### Task 10: Sandbox proof (ADR Test plan 1–6)

Use `kubectl -n platform-apps port-forward svc/litellm 4000:4000` and a
master key read into a shell variable from the Secret (never echoed):
`MK=$(kubectl -n platform-apps get secret litellm -o jsonpath='{.data.LITELLM_MASTER_KEY}' | base64 -d)`.

- [ ] **1.** Applications Synced/Healthy on the branch SHA
  (`.status.sync.revisions[]`); pod 3/3 Ready; `GET /health/readiness` 200
  with the DB connected; Deployment annotations equal the spec.
- [ ] **2.** `GET /v1/models` lists `free` and `paid`; one
  `POST /v1/chat/completions` `model: free` returns 200; `GET /spend/logs`
  shows it (model + provider, no prompt text in evidence).
- [ ] **4 (run first: Entrim credit).** Owner sets all five free keys to an
  invalid value (`sops set`, one commit), push; force ESO refresh
  (`kubectl -n platform-apps annotate externalsecret litellm force-sync=$(date +%s) --overwrite`,
  test-only); wait for the new pod; request `model: free` answers from
  `paid`; spend log cost > 0. Then `git revert` that commit, push, refresh.
- [ ] **3 + 5.** Owner sets only `GROQ_API_KEY` invalid (one commit), push,
  refresh. Prove Reloader: Secret UID == baseline, `last-reloaded-from`
  names `litellm`, pod start > Secret update. Request `model: free` → 200;
  spend log shows a non-Groq provider. Revert the commit, push, refresh.
- [ ] **6.** Browser to `https://litellm-<env>.<tailnet>.ts.net/ui`
  (`docs/testing/ui-checks.md`, Mailpit OTP): a `litellm-admins` member
  signs in as admin; a non-member is refused by Pocket ID. Bootstrap login
  still works. `GET /mcp-rest/tools/list` shows `tailscale_mcp`,
  `argocd_mcp`, `openrouter_mcp`; Tailscale exposes only `list_devices` and
  `device_action`. If ArgoCD answers 403 on Host, add
  `static_headers: {Host: localhost}` to `argocd_mcp` (or change
  `--allowed-host-header`), push, re-check.
- [ ] **Nothing else moved:** hosts == baseline + `litellm-<env>`; apps diff
  shows only the two new rows; `ts-*` pods only + one.
- [ ] **Evidence comment** in the PR (template in `testing-app-changes`
  step 7). Keys the owner did not supply → those checks under
  "Not verified" with the reason; PR stays not-ready.

### Task 11: After merge (cleanup step, separate child)

- [ ] In the state checkout set both override values to `master` (or delete
  `litellm_test_override.tf`), plan (expect only root revisions and the
  provider branch), apply, confirm `root` `master` Synced/Healthy and the
  `ClusterGitRepository` on `master`. Keep the LiteLLM Ingress (D15).
- [ ] Follow-up PR when the owner confirms SSO: `disable_env_credential_login: true`.

## Deviations

- Task 3, owner values (owner permission, standing automation prompt section 7):
  no `WAITING ON OWNER` stop. Provider and Tailscale keys were read from the
  POC `.env` without printing them. `TAILSCALE_TAILNET` stays the literal `-`
  in values (non-secret, the API key's own tailnet). The POC
  `ARGOCD_API_TOKEN` (production) and its `DATABASE_URL` were not used.
- Task 9/10 must, before test 6, `sops set` `ARGOCD_API_TOKEN` (sandbox
  `cursor-mcp` token) and `PROXY_ADMIN_ID` (owner's sandbox Pocket ID `sub`,
  read with the sandbox `STATIC_API_KEY`); both are empty now.
  `sops set` / `decrypt` needs `examples/complete/secrets/age.key`, which this
  worktree does not have.
- Task 3 Step 1: `sops --config …/.sops.yaml` matches no rule (the path regex
  is relative to the config file), so the files were encrypted as
  `dummy-secrets-init.sh` does: `--age <public recipient>` with the same
  `encrypted_regex`. Later edits need
  `SOPS_AGE_KEY_FILE` only; `sops set` reads the recipient from the file. Role/URI password equality was checked
  on the plaintext before it was deleted.
- Task 4: `scripts/check-litellm.sh` renders with `--skip-tests` (the chart has
  a `helm test` hook Pod that Argo CD does not apply). Both sidecars were
  started locally in Docker with the spec flags and listen on loopback;
  `argocd-mcp` starts with an empty `ARGOCD_API_TOKEN`, and `tailscale-mcp`
  needs a bearer token of 32+ characters (ours is 64).
- Task 6: no `depends_on` on `kubernetes_secret_v1.litellm_oidc` (terraform-skill
  review: the client reference already orders it).
- Task 5: `scripts/test-terraform-native.sh` fails on the Hermes roster check
  on `master` too (pre-existing, not from this branch).
- Task 7/9: `tailscale-mcp` exits with an empty `TAILSCALE_API_KEY`, so a
  cluster with freshly generated secrets has a not-Ready LiteLLM pod until the
  key is set (documented in `setup-cluster/apps.md`).
- Task 8: shared-namespace checklist passes (names `litellm*` only; SA
  `litellm`, `createNamespace: "false"`; namespace from
  `terraform/namespaces.tf`; no CRDs, operators, Role or ClusterRole).

