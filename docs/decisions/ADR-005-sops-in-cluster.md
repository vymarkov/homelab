# ADR-005: In-cluster SOPS-based secret management

## Status

Accepted

Superseded by [ADR-052](ADR-052-eso-sops-provider.md) after the ADR-052
release N+1 cutover. Until then this operator stays installed.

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
| Argo CD | ApplicationSet syncs Git paths | No decrypt plugin / operator; cannot consume age-encrypted `SopsSecret` CRs from Git alone |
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
  stay a careful Terraform seed or documented one-shot (same class as ADR-003
  argocd-backup S3 secret): **bootstrap forever**, never casually committed, and
  never expected to "move to Git" later.
- Terraform should shrink after day-2 app secrets move in-cluster (ADR-002
  follow-up); the age private key itself remains a permanent out-of-band/
  TF-owned bootstrap + DR dependency.

Out of scope for this ADR: implementing the operator install, migrating every
app, or changing Pocket ID / OIDC (not applicable here).

## Decision

**Recommend `isindir/sops-secrets-operator` (SOPS Secrets Operator)** as the
in-cluster mechanism for materializing Kubernetes Secrets from age-encrypted
Git content.

### Why this primary choice

1. **Reuses SOPS + age** we already use for tfvars — encrypt `SopsSecret` CR
   manifests with the same age recipients / `.sops.yaml` patterns.
2. **Fits Argo CD without a Config Management Plugin** — Argo syncs encrypted
   `SopsSecret` CRs as ordinary YAML (no CMP / decrypt-at-sync). ApplicationSet
   schema stays the same; **`features.yaml` will gain entries** for the operator
   (and optionally dedicated secrets paths) in implement PRs — content grows,
   schema does not change.
3. **Apps get normal Secret consumption** — `secretKeyRef` / `envFrom` /
   `existingSecret` instead of plaintext Helm env from Terraform.
4. **Clear bootstrap boundary** — Terraform (or a sealed one-shot) seeds the
   age private key into the operator namespace once and forever for bootstrap/
   DR; day-2 secrets live only in Git as encrypted `SopsSecret` CRs.

### Normative shape (target)

1. Install **sops-secrets-operator** via Argo (preferred once bootstrap allows)
   or a short-lived Terraform Helm release if chicken-egg requires it.
2. Store the **age private key** as a Kubernetes Secret in the operator
   namespace (RBAC-restricted). Do **not** commit the private key. This Secret
   is permanent bootstrap + DR (re-seed on cluster wipe **before** any
   `SopsSecret` can decrypt) — same class as ADR-003 argocd-backup S3 secret,
   not a day-2 artifact that later moves to Git.
3. Commit **encrypted `SopsSecret` CRs** (isindir CRD) under Git paths Argo
   already syncs (e.g. `argocd/atuin/` or a dedicated `argocd/secrets/` path
   gated by `features.yaml`). What gets committed encrypted is the **`SopsSecret`
   custom resource**, not arbitrary encrypted Secret YAML. Whole-file encrypted
   Secret manifests are a **KSOPS** path (see Alternatives) and are **not**
   what this operator consumes.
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
- **Current verified pin for this lab (k8s 1.33):** chart/operator line compatible
  with **0.22.0**, as pinned in Phase B PR **#24**. Prefer that install-PR pin
  over older matrix examples. (Do not treat this ADR as a forever version lock —
  if #24 or a follow-up bumps the pin, follow the install PR.)

If the chart name, repo URL, or CRD API group changes before implementation,
update the install PR and amend this ADR’s implementation notes — the
**decision** is “in-cluster SOPS operator that consumes age-encrypted `SopsSecret`
CRs from Git and emits native Secrets,” not a forever pin to one tag.

### Migration sketch — Atuin first

| Step | Action |
| --- | --- |
| 1 | Ensure age private key Secret exists for the operator (TF one-shot or documented kubectl from local age key — never in Git). This is permanent bootstrap/DR, not a migration leftover. |
| 2 | Create a `SopsSecret` holding the **existing** Atuin DB password / `ATUIN_DB_URI` material (export from the live Secret or the current TF-managed value — **do not** mint a new password in the `SopsSecret`). Encrypt with age; commit under the Atuin Argo path. |
| 3 | Sync via ApplicationSet with **operator before consumers** (negative sync-wave / depends-on so the operator Application is Healthy before apps that need materialized Secrets). Operator materializes a `Secret` in the Atuin namespace. |
| 4 | Point Atuin Helm at `existingSecret` / `secretKeyRef` / `envFrom` (chart-dependent); remove plaintext `ATUIN_DB_URI` from `terraform/atuin.tf` values. **Single-writer during cutover**: one credential source of truth — do not leave TF `random_password` minting a different value than the Secret Helm will read. |
| 5 | Terraform may still create the CNPG role/database; stop generating and embedding the app password in Helm values once the in-cluster Secret is authoritative. |
| 6 | After Healthy: optionally **rotate** (update CNPG role password + `SopsSecret` together as an explicit rotation) or `state rm` obsolete `random_password` resources used only for inlined Helm env. Do not rotate by blindly regenerating a new password in the `SopsSecret` alone — that breaks Atuin against the existing CNPG role. |

Order matters: **operator + age key → encrypted `SopsSecret` in Git → Secret
exists → Helm references Secret → remove TF inline password**. Do not cut TF
password injection before the Secret is present or the app will fail to start.
Cutting over with a **different** password than the live CNPG role also fails
Atuin — reuse the existing credential unless performing an explicit coordinated
rotation.

## Alternatives Considered

### KSOPS as Argo CD Config Management Plugin (CMP)

- Pros: Very Argo-native; decrypts at sync time; no separate operator CRD; strong
  GitOps story for **whole-file encrypted Secret YAML** (the path this ADR does
  **not** use with isindir)
- Cons: Couples decryption to Argo CMP setup (repo-server, plugin sidecar /
  ConfigManagementPlugin); harder to reason about when ApplicationSet + multiple
  sources evolve; secrets only exist after Argo sync (no independent controller
  reconciliation); still needs age key on the Argo repo-server side
- Deferred: Excellent fallback if we reject an operator CRD or want pure
  encrypted Secret manifests without `SopsSecret`. Not primary because CMP
  operational cost is higher than syncing ordinary `SopsSecret` CRs for this
  homelab.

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

- Day-2 app secrets can live encrypted in Git as `SopsSecret` CRs and become
  normal Kubernetes Secrets for `secretKeyRef` / `envFrom`
- Unblocks Atuin (and later Linkding, backup creds, etc.) from Terraform-inlined
  passwords as apps move under Argo
- Shrinks ADR-002 bootstrap Secrets surface over time (day-2 app secrets — **not**
  the age private key, which remains bootstrap forever)
- Keeps a single encryption story: SOPS + age offline and in-cluster

### Negative / risks

- **Chicken-egg + permanent DR**: age private key must exist in-cluster before
  any encrypted `SopsSecret` can decrypt; on cluster wipe / DR, re-seed the age
  private key **before** any `SopsSecret` can decrypt. Losing that key loses
  decrypt capability for all Git CRs for that recipient (backups of age key
  remain offline/out-of-band **forever** — not a one-shot that disappears after
  bootstrap)
- **Blast radius of the in-cluster age key**: the private key Secret can decrypt
  every Git secret encrypted for that recipient; a compromise expands blast
  radius across all such CRs
- New CRD / operator to upgrade and monitor
- Misconfigured RBAC or a too-wide age key Secret could expand blast radius
- Temporary dual path while Atuin still has TF-inlined password during migration;
  minting a **new** password in the `SopsSecret` without coordinating the CNPG
  role breaks the app
- **Sync ordering / prune blast radius**: operator must sync before consumers
  (negative wave / depends-on). Disabling or pruning the operator or `SopsSecret`
  Applications casually has blast radius — Secrets may linger stale or stop
  updating; deleting a `SopsSecret` may delete or orphan the materialized
  `Secret` depending on operator ownership/GC behavior (verify at implement
  time). Prefer `preserveResourcesOnDeletion` where appropriate; do not prune
  the operator Application casually
- Chart/operator version drift vs our cluster Kubernetes version (verify matrix
  at install time; follow #24’s 0.22.0-compatible pin for k8s 1.33)

### Mitigations

- Document age key bootstrap as TF-owned or a sealed one-shot runbook (**bootstrap
  forever** / DR re-seed); never commit the private key; restrict Secret access
  to the operator SA; keep an offline backup of the age private key indefinitely
- Consider an **optional dedicated age recipient** for in-cluster secrets vs
  offline tfvars so a cluster key compromise does not decrypt terraform.enc.tfvars
- Migrate **one consumer (Atuin)** first; expand after Healthy
- **Password continuity**: encrypt the existing DB password into the first
  `SopsSecret`; single-writer during cutover; rotate only as an explicit
  CNPG-role + `SopsSecret` change after Healthy
- Pin chart/app version in the install PR (see #24 / 0.22.0 for this lab’s
  k8s 1.33); follow upstream k8s/sops compatibility table
- Keep TF able to recreate bootstrap Secrets until the operator path is proven
  (do not delete TF secret wiring in the same PR as the first encrypted CR)
- Use Argo sync-waves / depends-on so operator → `SopsSecret` → consumer Helm;
  document (and verify in the install PR) whether removing a `SopsSecret` from
  Git deletes the child `Secret`; set `preserveResourcesOnDeletion` on operator /
  secrets Applications where pruning would be unsafe

## Implementation notes

This ADR is **docs-only**. Follow-up PRs own operator install and Atuin cutover.

Suggested phases:

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR accepted | Status → Accepted |
| B | Install sops-secrets-operator (Argo app or TF Helm); apply CRDs; wire sync-wave so operator precedes consumers; add `features.yaml` entry; pin chart per #24 (0.22.0-compatible for k8s 1.33) | Operator Running; CRD present |
| C | Bootstrap age private key Secret (TF or one-shot); document recovery / DR re-seed forever | Operator can decrypt a test `SopsSecret` |
| D | Atuin: encrypted `SopsSecret` with **existing** password → Secret → Helm `secretKeyRef` / `existingSecret` (single-writer; no blind new password) | Atuin Healthy without TF-inlined password |
| E | Optionally rotate (CNPG + `SopsSecret`) or remove obsolete TF password→Helm wiring; keep DB role creation as needed | `terraform plan` no longer manages Atuin DB URI secret material |
| F | Optional: move other bootstrap secrets (e.g. argocd-backup S3) the same way — **except** the age private key itself, which stays TF/one-shot forever | ADR-002 bootstrap Secrets list shrinks |

Feature toggle: add an ApplicationSet / `features.yaml` entry (e.g.
`platform-sops-secrets-operator` or secrets under existing app paths) when the
install lands in Git — exact name left to the implementation PR. Schema of
`features.yaml` stays the same; content grows.

OIDC / Pocket ID: day-2 app passwords still prefer `SopsSecret`. **Exception
(Layer 3):** when the same Terraform root creates a Pocket ID OIDC client
(e.g. Coder), it may also seed the consumer cluster `Secret` from provider
outputs (`kubernetes_secret_v1`) so multi-cluster applies do not require
editing encrypted Git SopsSecrets for that client id/secret. The age private
key and offline `terraform.enc.tfvars` paths are unchanged.
