# ADR-052 ESO + eso-sops-provider Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> (or superpowers:subagent-driven-development) to implement this plan task by
> task. Repo skills: `adding-an-app`, `changing-app-secrets`,
> `testing-app-changes`, `committing-and-pushing`, `terraform-skill`.
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Public module and GitOps objects for ADR-052 release N, with
`examples/complete` still on sops-secrets-operator.

**Architecture:** Two Terraform Helm releases (defaults off), Terraform CA
and TLS Secret, Argo bootstrap objects gated by the root kustomize include,
and ApplicationSet `secretsBackend` + `esoSopsCutover` so SopsSecret and
ExternalSecret never write the same Secret. Both ESO flags keep SopsSecret
paths; `eso_sops_cutover` switches paths and orphan-prunes in one apply.

**Tech Stack:** Terraform (`hashicorp/helm` 3.1.1, `hashicorp/tls` ~> 4.1,
`hashicorp/time` ~> 0.12, `hashicorp/kubernetes` ~> 2.35), ESO chart
`3.0.0`, eso-sops-provider chart `0.1.2` / image `v0.1.2`, Argo CD
ApplicationSet, SOPS.

**Spec:** [2026-12-19-adr-052-eso-sops-provider-design.md](../specs/2026-12-19-adr-052-eso-sops-provider-design.md).
**Decision record:** [ADR-052](../../decisions/ADR-052-eso-sops-provider.md).

## Global Constraints

- One PR (`feat/adr-052-eso-sops`). Do not merge without the owner's explicit approval.
- ADR-052 stays `Proposed`.
- Never write the private Forgejo host, owner or repository into this repo.
- Never print secret values, tokens, age keys, or URIs with credentials.
- `examples/complete/main.tf` runs on ESO dummy secrets: operator off, both
  ESO flags and `eso_sops_cutover = true` as literals (the operator is gone,
  so it must not stay on SopsSecret paths).
- Do not add a `variable` block under `examples/`.
- Every new `helm_release` is gated by `<component>_enabled` default `false`.
- `create_namespace = true` on ESO; provider namespace is a Terraform exception.
- Cluster tests only on the owner's k3d sandbox; default sandbox stays on the operator.
- Commits: Conventional Commits; do not commit unless the owner asks.

## Review Focus

1. Enabling only one of the two new flags must fail plan, not install a half stack.
2. `secretsBackend=sops` must not apply any `ExternalSecret`.
3. `secretsBackend=eso` must not apply any `SopsSecret`.
4. A `root` sync with the new flags off must not require ESO or provider CRDs.
5. Server certificate SANs must match the in-cluster Service DNS names exactly.

---

### Task 1: Spec, plan, and static contract script

**Files:**
- Create: `docs/superpowers/specs/2026-12-19-adr-052-eso-sops-provider-design.md`
- Create: `docs/superpowers/plans/2026-12-19-adr-052-eso-sops-provider.md`
- Create: `scripts/check-eso-sops.sh`
- Create: `scripts/test-check-eso-sops.sh`

**Interfaces:**
- Produces: `scripts/check-eso-sops.sh` asserts pins, placeholder URL, no
  private host literal, ExternalSecret inventory, and `secretsBackend` wiring.

- [ ] **Step 1: Write `scripts/test-check-eso-sops.sh`** that fails when the
  checker is missing, then add `scripts/check-eso-sops.sh` with the assertions
  in Interfaces.
- [ ] **Step 2: Run** `bash scripts/test-check-eso-sops.sh` — fixture cases
  pass; live tree fails until later tasks land the objects.
- [ ] **Step 3: Commit** only if the owner asked.

### Task 2: Terraform providers, variables, ESO release

**Files:**
- Modify: `terraform/providers.tf` (add `hashicorp/time`)
- Modify: `terraform/variables.tf` (five variables + validation)
- Create: `terraform/external-secrets.tf`
- Modify: `terraform/namespaces.tf` (`depends_on` the new Helm releases)

**Interfaces:**
- Produces: `var.external_secrets_enabled`, `helm_release.external_secrets`
  chart `external-secrets` version `3.0.0`, namespace `external-secrets`,
  `create_namespace = true`.

- [ ] **Step 1: Add failing assertions** to `scripts/check-eso-sops.sh` for
  the ESO pin and default-false flag.
- [ ] **Step 2: Run** `bash scripts/check-eso-sops.sh` — expect FAIL.
- [ ] **Step 3: Write** `terraform/external-secrets.tf` and the variables.
- [ ] **Step 4: Run** `devbox run -- terraform -chdir=terraform fmt` and
  `devbox run -- terraform -chdir=terraform init -backend=false` then
  `validate`.
- [ ] **Step 5: Commit** only if the owner asked.

### Task 3: Provider namespace, TLS, bootstrap Secrets, Helm release

**Files:**
- Create: `terraform/eso-sops-provider.tf`
- Modify: `docs/best-practices/terraform-k8s.md` (namespace exception)

**Interfaces:**
- Consumes: `var.eso_sops_provider_enabled`, `var.sops_age_private_key`,
  `var.secrets_repo_clone_url`, `var.secrets_repo_read_token`.
- Produces: namespace `eso-sops-provider-system`; Secrets
  `eso-sops-provider-secrets-api-tls`, `secrets-repo-age-key`,
  `secrets-repo-token`; `helm_release.eso_sops_provider` chart `0.1.2`,
  values `httpPlain: false`, `webhook.enabled: false`,
  `tls.secretName: eso-sops-provider-secrets-api-tls`; output
  `eso_sops_provider_ca_bundle` (base64 CA PEM) and
  `eso_sops_provider_server_cert_not_after`.

- [ ] **Step 1: Extend** `scripts/check-eso-sops.sh` for chart pin, namespace
  name, TLS Secret name, `httpPlain` false.
- [ ] **Step 2: Run** checker — FAIL until the file exists.
- [ ] **Step 3: Write** CA (`tls_private_key` + `tls_self_signed_cert`,
  10 years), `time_rotating` 300 days, server key +
  `tls_locally_signed_cert` with the two SANs and `early_renewal_hours = 720`.
- [ ] **Step 4: Gate** every resource on `var.eso_sops_provider_enabled`.
  Preconditions: ESO enabled, age key, clone URL, token non-empty.
- [ ] **Step 5: `terraform validate`**. Never print PEM or token values.

### Task 4: Bootstrap GitOps objects and root patches

**Files:**
- Create: `argocd/bootstrap/eso-sops/kustomization.yaml`
- Create: `argocd/bootstrap/eso-sops/clustergitrepository.yaml`
- Create: `argocd/bootstrap/eso-sops/secretstores.yaml`
- Modify: `terraform/argocd.tf` (include directory; patch `caBundle` and
  `spec.url`; set `secretsBackend`; merge enable override if needed)
- Modify: `argocd/bootstrap/applicationset.yaml` (Git default
  `secretsBackend: sops`)

**Interfaces:**
- Consumes: `eso_sops_provider_ca_bundle`, `var.secrets_repo_clone_url`.
- Produces: `ClusterGitRepository/secrets-repo` with placeholder URL;
  bootstrap SA/token/SecretStore for `atuin`, `pocket-id`, `homepage`,
  `vaultwarden`, `coder`, `platform-apps`; root path `bootstrap-eso` /
  `profiles/k3d-eso` only when both flags are on.

- [ ] **Step 1: Checker** asserts placeholder URL, empty `caBundle`,
  `allowOwnNamespace: true`, webhook URL host literal.
- [ ] **Step 2: Write** the three bootstrap files. Token Secrets use type
  `kubernetes.io/service-account-token`, label
  `external-secrets.io/type: webhook`, annotation
  `kubernetes.io/service-account.name: eso-sops-reader`, sync-wave `-1`.
- [ ] **Step 3: Patch** root kustomize. `kustomize build argocd/bootstrap`
  without the include must succeed (no ESO CRDs required).
- [ ] **Step 4: Extend** `scripts/check-argocd-code-repo.sh` if generator
  values gain `secretsBackend`.

### Task 5: ExternalSecret manifests and ApplicationSet path switch

**Files:**
- Create: `argocd/apps/<app>/externalsecrets/*.yaml` for the seven helm apps
- Create: `argocd/<app>/eso/kustomization.yaml` + ExternalSecrets for CNPG rows
- Create: `argocd/apps/homepage-eso/` kustomization + `homepage-auth`
- Create: `argocd/eso/postgresql/` SecretStore objects + overlay patch docs
- Modify: `argocd/config/features.yaml` (`esoSecretsPath` / `esoSourcePath`)
- Modify: `argocd/bootstrap/applicationset.yaml` (select paths by
  `secretsBackend` and `esoSopsCutover`)
- Modify: `scripts/check-secrets-path.sh`

**Interfaces:**
- Consumes: SecretStore name `eso-sops`.
- Produces: ExternalSecrets listed in the spec inventory; `refreshInterval: 1m`
  in the ordinary files (spec R7).

- [ ] **Step 1: Checker** lists every expected ExternalSecret name and
  namespace; CNPG roles require basic-auth type and `cnpg.io/reload`.
- [ ] **Step 2: Write** one ExternalSecret per template. `creationPolicy: Owner`.
- [ ] **Step 3: ApplicationSet** uses `esoSecretsPath` / `esoSourcePath` only
  when `secretsBackend` is `eso` AND `esoSopsCutover` is `"true"`. An app with
  a non-empty `sourceRepoUrl` (consumer source override, prod `app-homepage`)
  keeps its `sourcePath`.
- [ ] **Step 4: `kustomize build`** every new overlay; `check-secrets-path.sh`.

### Task 6: Cutover sync options, docs, ADR pointers, rollout

**Files:**
- Modify: `argocd/bootstrap/applicationset.yaml` (cutover sync options when
  Terraform patches `esoSopsCutover=true`)
- Create: `docs/runbooks/eso-sops-provider.md`
- Create: `docs/rollouts/ADR-052-eso-sops-provider.md`
- Modify: `docs/decisions/ADR-005-sops-in-cluster.md` (pointer; status stays
  until N+1)
- Modify: `docs/decisions/ADR-034-public-homelab-repo.md` (pointer to ADR-052)
- Modify: `docs/sops-age-secrets.md` (new path, examples still operator)
- Modify: `docs/agents/secret-exceptions.md` only if a new exception appears
  (none expected)

**Interfaces:**
- Consumes: `var.eso_sops_cutover`.
- Produces: rollout steps for consumer SOPS, certificate bootstrap, cutover,
  rollback; runbook for cert and token rotation.

- [ ] **Step 1: Checker** asserts cutover patch paths exist in `argocd.tf`
  and that `secretsBackend` is `eso` only with `eso_sops_cutover`.
- [ ] **Step 2: Write** the runbook and rollout. Rollout uses placeholders
  only.
- [ ] **Step 3: Add** ADR pointers without marking ADR-052 Accepted.

### Task 7: Static checks, terraform-skill, sandbox default-off proof

**Files:**
- Modify: any checker the earlier tasks added
- Test: `scripts/check-*.sh`, `scripts/test-*.sh`, kustomize builds,
  `scripts/check-terraform-module.sh`

- [ ] **Step 1: Run** the testing-app-changes static check loop.
- [ ] **Step 2: Run** `terraform-skill` twice on the Terraform diff; fix
  every finding after each run.
- [ ] **Step 3: On the reused sandbox**, plan with flags default off. Expect
  no ESO/provider resources, no Ingress/Namespace/`ts-*` destroy.
- [ ] **Step 4: Record** that full cutover proof needs owner consumer flags
  and SOPS values. Do not enable the new operators on `examples/complete`.
