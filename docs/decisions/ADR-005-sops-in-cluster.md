# ADR-005: In-cluster SOPS-based secret management

## Status

Proposed

## Date

2026-09-14

## Context

ADR-002 moved day-2 apps toward Argo CD (ApplicationSet + `features.yaml`) and
kept Terraform for **minimal bootstrap**, including:

> Bootstrap Kubernetes Secrets **until** ESO/SOPS-in-cluster exists

Today that gap is still open:

| Layer | What exists | Gap |
| --- | --- | --- |
| Offline SOPS + age | `.sops.yaml`, decrypt scripts, `terraform/terraform.enc.tfvars` | Encrypts **tfvars**, not in-cluster app Secrets |
| Terraform | `random_password` → Helm values (e.g. Atuin `ATUIN_DB_URI` inlined in `atuin.tf`) | Passwords land in Terraform state / Helm values as plaintext env |
| Argo CD | ApplicationSet syncs Git paths | No decrypt plugin / operator; cannot consume age-encrypted Secret YAML from Git alone |
| Cluster | No ESO / KSOPS / sops-operator yet | Apps cannot use `envFrom` / `secretKeyRef` sourced from Git-encrypted material |

Concrete pain (Atuin as first consumer):

1. Terraform generates a DB password and embeds it into Helm env (`ATUIN_DB_URI`).
2. That couples secret lifecycle to Terraform apply and keeps credentials in TF
   state / rendered values instead of a normal Kubernetes Secret referenced by
   the chart.
3. Once Atuin Helm moves fully under Argo (ADR-002 / ADR-003 cutover), we still
   need a Git-safe way to ship the Secret without putting passwords in cleartext
   Helm values in the repo.

Constraints we already chose elsewhere:

- Prefer **GitOps-first** (Argo owns day-2 desired state).
- Reuse **existing SOPS + age** keys and `.sops.yaml` habits where possible.
- Age **private** key bootstrap into the cluster is a chicken-egg problem — must
  stay a careful one-shot / Terraform seed, not casually committed.
- Terraform should shrink after secrets move in-cluster (ADR-002 follow-up).

Out of scope for this ADR: implementing the operator install, migrating every
app, or changing Pocket ID / OIDC (not applicable here).

## Decision

**Recommend `isindir/sops-secrets-operator` (SOPS Secrets Operator)** as the
in-cluster mechanism for materializing Kubernetes Secrets from age-encrypted
Git content.

### Why this primary choice

1. **Reuses SOPS + age** we already use for tfvars — encrypt `SopsSecret` (or
   equivalent) manifests with the same age recipients / `.sops.yaml` patterns.
2. **Fits Argo CD without a Config Management Plugin** — Argo syncs encrypted
   CRs as ordinary YAML; the operator decrypts in-cluster and creates/updates
   native `Secret` objects. ApplicationSet + `features.yaml` stay unchanged.
3. **Apps get normal Secret consumption** — `secretKeyRef` / `envFrom` /
   `existingSecret` instead of plaintext Helm env from Terraform.
4. **Clear bootstrap boundary** — Terraform (or a sealed one-shot) seeds the
   age private key into the operator namespace once; day-2 secrets live only in
   Git as encrypted CRs.

### Normative shape (target)

1. Install **sops-secrets-operator** via Argo (preferred once bootstrap allows)
   or a short-lived Terraform Helm release if chicken-egg requires it.
2. Store the **age private key** as a Kubernetes Secret in the operator
   namespace (RBAC-restricted). Do **not** commit the private key.
3. Commit **encrypted** `SopsSecret` CRs under Git paths Argo already syncs
   (e.g. `argocd/atuin/` or a dedicated `argocd/secrets/` path gated by
   `features.yaml`).
4. Operator decrypts → creates namespaced `Secret` objects.
5. Helm / Kustomize workloads reference those Secrets (`existingSecret`,
   `env.valueFrom.secretKeyRef`, `envFrom.secretRef`).
6. Stop inlining passwords into Terraform Helm values; TF may still create DB
   roles / users initially (CNPG) without embedding the app URI password.

### Chart / version note (non-binding)

As of this ADR draft (2026-09-14), upstream documents:

- Repo: `https://github.com/isindir/sops-secrets-operator`
- Helm repo: `https://isindir.github.io/sops-secrets-operator/`
- Chart name: `sops/sops-secrets-operator`
- Recent matrix example: chart **0.28.1** / operator **0.21.2** (verify at
  implement time — pin explicitly in the install PR; do not treat this ADR as
  a version lock).

If the chart name, repo URL, or CRD API group changes before implementation,
update the install PR and amend this ADR’s implementation notes — the
**decision** is “in-cluster SOPS operator that consumes age-encrypted Git CRs
and emits native Secrets,” not a forever pin to one tag.

### Migration sketch — Atuin first

| Step | Action |
| --- | --- |
| 1 | Ensure age private key Secret exists for the operator (TF one-shot or documented kubectl from local age key — never in Git). |
| 2 | Create a `SopsSecret` (or encrypted Secret manifest supported by the operator) holding Atuin DB password / `ATUIN_DB_URI` parts; encrypt with age; commit under the Atuin Argo path. |
| 3 | Sync via ApplicationSet; operator materializes a `Secret` in the Atuin namespace. |
| 4 | Point Atuin Helm at `existingSecret` / `secretKeyRef` / `envFrom` (chart-dependent); remove plaintext `ATUIN_DB_URI` from `terraform/atuin.tf` values. |
| 5 | Terraform may still create the CNPG role/database; stop generating and embedding the app password in Helm values once the in-cluster Secret is authoritative. |
| 6 | After Healthy: shrink TF secret surface; optionally `state rm` obsolete `random_password` resources used only for inlined Helm env. |

Order matters: **operator + age key → encrypted CR in Git → Secret exists →
Helm references Secret → remove TF inline password**. Do not cut TF password
injection before the Secret is present or the app will fail to start.

## Alternatives Considered

### KSOPS as Argo CD Config Management Plugin (CMP)

- Pros: Very Argo-native; decrypts at sync time; no separate operator CRD; strong
  GitOps story for encrypted plain Secret YAML
- Cons: Couples decryption to Argo CMP setup (repo-server, plugin sidecar /
  ConfigManagementPlugin); harder to reason about when ApplicationSet + multiple
  sources evolve; secrets only exist after Argo sync (no independent controller
  reconciliation); still needs age key on the Argo repo-server side
- Deferred: Excellent fallback if we reject an operator CRD or want pure
  encrypted Secret manifests without `SopsSecret`. Not primary because CMP
  operational cost is higher than syncing ordinary CRs for this homelab.

### External Secrets Operator (ESO) with cloud / KMS backends

- Pros: Mature; refresh/rotation patterns; many providers
- Cons: Primary strength is **pulling from external stores** (AWS SM, GCP SM,
  Vault, etc.). Age-encrypted files already in Git are a weaker fit unless we
  add a store we do not have; would duplicate our offline SOPS+age workflow
- Rejected as primary for **Git + age** secrets. Revisit if we later centralize
  secrets in Vault/cloud SM.

### helm-secrets / helm + SOPS wrapper at render time

- Pros: Familiar to Helm-centric workflows; encrypts values files
- Cons: Pulls decryption into Helm tooling / CI / whoever runs `helm template`;
  fights Argo GitOps-first (ADR-002); easy to reintroduce secrets into rendered
  manifests or local caches
- Rejected: Wrong control plane for this repo’s direction.

### Stay Terraform-only (`random_password` → Helm values / TF-managed Secrets)

- Pros: Already works; no new operators; DR path is one `terraform apply`
- Cons: Passwords in TF state; blocks clean Argo cutover of apps like Atuin;
  contradicts ADR-002 “bootstrap Secrets until ESO/SOPS-in-cluster exists”
- Rejected as the long-term model; acceptable only until this ADR is implemented.

### Bitnami Sealed Secrets

- Pros: Popular; controller + sealed blobs in Git
- Cons: Different crypto/tooling than existing SOPS+age; another mental model
  beside `.sops.yaml`
- Rejected: Prefer one encryption toolchain (SOPS+age) end-to-end.

## Consequences

### Positive

- Day-2 app secrets can live encrypted in Git and become normal Kubernetes
  Secrets for `secretKeyRef` / `envFrom`
- Unblocks Atuin (and later Linkding, backup creds, etc.) from Terraform-inlined
  passwords as apps move under Argo
- Shrinks ADR-002 bootstrap Secrets surface over time
- Keeps a single encryption story: SOPS + age offline and in-cluster

### Negative / risks

- **Chicken-egg**: age private key must exist in-cluster before any encrypted CR
  can decrypt; losing that key loses decrypt capability (backups of age key
  remain offline/out-of-band)
- New CRD / operator to upgrade and monitor
- Misconfigured RBAC or a too-wide age key Secret could expand blast radius
- Temporary dual path while Atuin still has TF-inlined password during migration
- Chart/operator version drift vs our cluster Kubernetes version (verify matrix
  at install time)

### Mitigations

- Document age key bootstrap as TF-owned or a sealed one-shot runbook; never
  commit the private key; restrict Secret access to the operator SA
- Migrate **one consumer (Atuin)** first; expand after Healthy
- Pin chart/app version in the install PR; follow upstream k8s/sops compatibility
  table
- Keep TF able to recreate bootstrap Secrets until the operator path is proven
  (do not delete TF secret wiring in the same PR as the first encrypted CR)

## Implementation notes

This ADR is **docs-only**. Follow-up PRs own operator install and Atuin cutover.

Suggested phases:

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR accepted | Status → Accepted |
| B | Install sops-secrets-operator (Argo app or TF Helm); apply CRDs | Operator Running; CRD present |
| C | Bootstrap age private key Secret (TF or one-shot); document recovery | Operator can decrypt a test `SopsSecret` |
| D | Atuin: encrypted CR in Git → Secret → Helm `secretKeyRef` / `existingSecret` | Atuin Healthy without TF-inlined password |
| E | Remove obsolete TF password→Helm wiring; keep DB role creation as needed | `terraform plan` no longer manages Atuin DB URI secret material |
| F | Optional: move other bootstrap secrets (e.g. argocd-backup S3) the same way | ADR-002 bootstrap Secrets list shrinks |

Feature toggle: add an ApplicationSet entry (e.g. `platform-sops-secrets-operator`
or secrets under existing app paths) when the install lands in Git — exact name
left to the implementation PR.

OIDC / Pocket ID: not applicable to this secret-management decision.
