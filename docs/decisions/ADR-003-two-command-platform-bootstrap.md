# ADR-003: Two-command bootstrap — platform in Terraform, apps via Argo CD

## Status

Accepted (amended 2026-09-18: CNPG operator moved to Argo CD;
amended 2026-09-21: root Application applied by Terraform)

## Date

2026-09-17

## Context

ADR-002 established GitOps-first delivery: Terraform keeps a **minimal**
bootstrap set; Argo CD owns day-2 apps **and** (after bootstrap) operators and
CRs. Scaffolding under `argocd/` already lists platform Helm charts (CNPG
operator, **sops-secrets-operator**) as ApplicationSet candidates.

Operational goal for a fresh or recovered cluster:

1. **`terraform apply`** — platform **and** (by default) the Argo CD **root**
   Application (`kubernetes_manifest.argocd_root` ← `argocd/root-app.yaml`),
   which converges **applications** from Git via ApplicationSet +
   `features.yaml` (including the CNPG operator).
2. **Break-glass:** `kubectl apply -f argocd/root-app.yaml` when
   `argocd_root_app_enabled = false`, or after a greenfield Helm-only apply
   before Application CRDs exist at plan time.

Default path is one primary command (`terraform apply`). Greenfield clusters
may need a **Helm-first** step because `hashicorp/kubernetes`
`kubernetes_manifest` requires the `Application` CRD at **plan** time:

```bash
terraform apply -target=…helm_release.argocd   # or argocd_root_app_enabled=false
terraform apply                                 # creates root Application
```

**Prerequisites** (not counted as bootstrap commands; one-time / per machine):

- Kubernetes cluster + kubeconfig reachable by Terraform providers
  (`hetzner-k3s`, Talos/`terraform-talos`, or equivalent — **outside** the
  main `terraform/` apply unless that root also provisions nodes)
- `.env` with `PG_CONN_STR` (pg backend) and related credentials
- Decrypted tfvars via `./scripts/decrypt_secrets.sh`
- Tools via `devbox` (pinned terraform/kubectl/helm/sops)

Constraints:

- Argo CD itself remains a Terraform chicken-egg install (unchanged from ADR-002).
- In-cluster SOPS (sops-secrets-operator + age) is required so app secrets can
  leave Terraform over time; the **operator** must exist before apps that
  consume `SopsSecret` / `secretKeyRef` are useful.
- Age private key must never be committed to Git.
- Same Helm release must not be owned by both Terraform and Argo CD.
- Live PVCs / CNPG data must not be destroyed by GitOps disable (ADR-002
  `preserveResourcesOnDeletion` still applies to apps).

This decision **amends** ADR-002 where it said operators after bootstrap move
to Argo CD. Cloud APIs, OAuth clients, and tunnel/DNS stay in Terraform as in
ADR-002.

## Decision

1. **Bootstrap contract**
   - Primary: `terraform apply` provisions **platform** and, when
     `argocd_enabled && argocd_root_app_enabled` (default true for root when
     Argo is on), applies the root Application from `argocd/root-app.yaml`.
   - Break-glass: `kubectl apply -f argocd/root-app.yaml` if the TF flag is
     off.
   - Success criterion: after apply (and greenfield CRD readiness), platform
     is Ready and enabled apps are Synced/Healthy (or converging) without
     further manual Helm installs.

2. **Platform = Terraform Helm (and related K8s objects)**  
   Owned by Terraform (enable flags), including at minimum:
   - Argo CD
   - Tailscale Operator (beside `tailscale_oauth_client`)
   - CloudNativePG **operator** (always Terraform)
   - Shared CNPG **Cluster**: stay in Terraform until an explicit migration;
     app-owned CRs (`Database`, ScheduledBackup under `argocd/`) are Argo
   - **sops-secrets-operator** + Secret `sops-age-key-file` (age private key
     material, key name `key`)
   - Bootstrap Secrets that apps still need on day 0 until migrated to
     `SopsSecret` (S3 backup creds, tunnel token, DB passwords, etc.)
   - Cloudflare Tunnel / DNS and other cloud API resources (since ADR-036:
     public Atuin WAF rule + operator token Secret in Terraform; tunnel and
     DNS via the Argo-managed cloudflare-operator)

3. **Apps = Argo CD only**  
   ApplicationSet + `argocd/config/features.yaml` (global unless a profile
   overlay sets `enabled`, ADR-026) manage application workloads
   and app-owned CRs (e.g. Atuin/Linkding, app Databases). Prefer
   Git toggles for apps; do not reintroduce those as long-lived Terraform
   `helm_release`s once migrated. **Argo CD backup** (Secret + CronJob + RBAC) is
   **Terraform platform** (`argocd_backup_enabled` in `terraform/argocd-backup.tf`),
   not an ApplicationSet app.

4. **SOPS operator via Terraform (not Argo)**  
   - Deploy chart with a pinned version compatible with cluster Kubernetes.
   - Create `sops-age-key-file` in namespace `sops` during the same apply,
     reading key material from env / local path / SOPS-decrypted tfvars — never
     from plaintext Git.
   - Accept that the age private key will reside in **Terraform state** (same
     class of risk as other seeded Secrets). Prefer state encryption / access
     control; keep an offline backup of the age identity.
   - Encrypted `SopsSecret` CRs and app `secretKeyRef` usage remain Git → Argo
     (day-2), after the operator is already Running.

5. **No dual ownership**  
   Platform charts owned by Terraform must **not** be enabled in
   `features.yaml`. Prefer **removing** ApplicationSet entries for those
   charts once TF owns them; until then keep `enabled: "false"` and treat
   `argocd/platform/<name>/` as **values reference only**. Never enable
   `platform-sops-secrets-operator` in Argo while
   Terraform manages the release.

   **Amendment (2026-09-18):** `platform-cnpg-operator` is **enabled in Argo**
   (community-aligned: operator + Cluster CRs in GitOps). Terraform no longer
   installs `helm_release.cloudnative_pg`; it may still create `postgresql`
   namespace Secrets and an optional cluster Helm chart when
   `cloudnative_pg_enabled` is true. Do not reintroduce the operator Helm
   release in Terraform.

6. **Root Application**  
   **Amendment (2026-09-21):** Terraform owns the root Application via
   `kubernetes_manifest.argocd_root` (`argocd_root_app_enabled`, default
   `true`), loading `argocd/root-app.yaml`. Root syncs only
   `argocd/bootstrap/` (ApplicationSet), never raw `features.yaml`.

   - Do **not** use `alekc/kubectl` solely for this; reuse
     `hashicorp/kubernetes`.
   - Greenfield: plan needs Application CRDs — apply Helm first
     (`-target` or `argocd_root_app_enabled = false`), then full apply.
   - **No** `resources-finalizer.argocd.argoproj.io` on root: that finalizer
     hangs TF destroy after Helm removes the Argo controller. Soft-stop apps
     via `features.yaml` + ApplicationSet `preserveResourcesOnDeletion`.

7. **Relationship to ADR-002**  
   - **Keeps:** GitOps for apps; ApplicationSet + features toggles;
     `preserveResourcesOnDeletion`; cloud APIs in Terraform; Argo Helm in TF.
   - **Changes:** Platform operators (SOPS and other platform
     Helm called out above) stay in Terraform for the bootstrap UX, instead
     of moving to Argo as ADR-002 originally suggested. **Exception:** CNPG
     operator is Argo-owned (see amendment above). Root Application is
     Terraform-applied bootstrap glue, not a day-2 app.

```mermaid
flowchart TB
  subgraph prereq [Prerequisites]
    cluster[Cluster + kubeconfig]
    env[.env / PG_CONN_STR / decrypted tfvars]
  end
  subgraph cmd1 ["terraform apply"]
    oauth[Tailscale OAuth]
    ts[Tailscale Operator]
    age[Secret sops-age-key-file]
    sops[sops-secrets-operator]
    argo[Argo CD Helm]
    root[root Application kubernetes_manifest]
    bootsec[Bootstrap Secrets]
    cloud[Cloudflare tunnel / DNS]
  end
  subgraph gitops [Argo sync from Git]
    appset[ApplicationSet]
    cnpgOp[CNPG operator via features]
    apps[Enabled apps from features.yaml]
    sopsCR[SopsSecret CRs in Git]
  end
  prereq --> cmd1
  age --> sops
  argo --> root
  root --> appset
  appset --> cnpgOp
  appset --> apps
  sops -.->|decrypts| sopsCR
  sopsCR -.->|materializes Secrets for| apps
  cnpgOp -.->|CRDs for| apps
```

## Alternatives Considered

### Platform operators via Argo CD (ADR-002 as written)

- Pros: Maximum GitOps; smaller Terraform surface; sync waves for ordering
- Cons: Bootstrap needs extra steps (seed age key, enable feature, wait for
  sync) before platform/secrets work; fails the bootstrap goal
- Rejected: for **platform**; still used for **apps**

### SOPS operator in Argo, age key via one-shot kubectl, rest in TF

- Pros: Avoids age key in Terraform state
- Cons: Third manual step; operator not guaranteed Ready after `terraform apply`
- Rejected: conflicts with single platform apply

### Fold root-app into Terraform (true one-command)

- Pros: One primary command; harder to forget root-app
- Cons: Blurs “platform vs apps”; `kubernetes_manifest` needs CRDs at plan
  (greenfield may need Helm-then-full apply); ApplicationSet still needs
  repo reachability / credentials timing
- **Accepted (2026-09-21):** `kubernetes_manifest` + `argocd_root_app_enabled`;
  rejected adding `alekc/kubectl` solely for one-apply greenfield

### External Secrets Operator instead of sops-secrets-operator

- Pros: Broader backend support
- Cons: We already standardize on SOPS+age for tfvars; operator reuses same
  identity; smaller conceptual jump
- Rejected for now; revisit only if we outgrow SOPS CRs

## Consequences

### Positive

- Default operator UX: one `terraform apply` installs platform and roots GitOps
- DR path: restore TF state/secrets → apply (root included when flag true)
- SOPS decrypt path exists before apps that need `SopsSecret`
- Avoids dual Helm ownership for platform charts
- Destroy of root no longer stuck on Argo cascade finalizer

### Negative / risks

- Age private key in Terraform state (mitigate: state access, encryption, offline
  key backup)
- Terraform surface stays larger than “minimal” ADR-002 ideal
- Agents/docs must not re-enable platform entries in `features.yaml` while TF
  owns them
- Temporary dual source of truth remains for apps still on TF Helm until
  migrated
- Greenfield may still need a Helm-first apply for Application CRDs

### Follow-ups

- [x] Add `terraform/` Helm + Secret for sops-secrets-operator (`*_enabled` flag)
      — **blocks** secret decryption before apps
- [ ] Prefer removing (or clearly marking reference-only) ApplicationSet entries
      for TF-owned platform charts (`platform-sops-secrets-operator`)
- [x] Move CNPG operator to Argo (`platform-cnpg-operator` enabled; remove TF
      `helm_release.cloudnative_pg`)
- [x] Update `docs/sops-age-key-bootstrap.md` to prefer TF seeding; kubectl as
      recovery/escape hatch
- [x] Replace draft “ADR-005” mentions with ADR-003
- [x] Amend ADR-002 status / Decision callouts for platform ownership
- [x] Fold root Application into Terraform (`kubernetes_manifest.argocd_root`)
