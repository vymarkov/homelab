# ADR-052: External Secrets Operator + eso-sops-provider replace sops-secrets-operator

- Status: Accepted (owner, 2026-12-20)
- Date: 2026-12-19
- Deciders: owner
- Related:
  - [ADR-005](ADR-005-sops-in-cluster.md) (sops-secrets-operator; **superseded**
    by this ADR once the cutover in D9 is done)
  - [ADR-034](ADR-034-public-homelab-repo.md) (public repo + private consumer;
    **amended**: encrypted `SopsSecret` files live in a dedicated private
    secrets repo, not in the consumer repo)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (minimal Terraform;
    D5 is an install exception of the same kind as sops-secrets-operator today)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations; unchanged,
    see D10)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces; the
    two operators get their own namespaces, see D5)
  - [ADR-035](ADR-035-argo-cluster-parameters.md) (cluster parameters; the
    provider's address is the in-cluster Service, not a hostname, see D7)
  - [ADR-043](ADR-043-forgejo-deploy.md) (Forgejo; the in-cluster Forgejo
    of ADR-043 is **not** the secrets host, see D3)
  - [eso-sops-provider](https://github.com/vymarkov/eso-sops-provider)
    (the provider this ADR adopts)

## Context

Today app Secrets managed by `SopsSecret` start as age-encrypted `SopsSecret`
CRs; some Secrets are Terraform-seeded exceptions
([secret-exceptions.md](../agents/secret-exceptions.md)). Argo CD applies the CR
from the code repo (`secretsPath` on seven app rows in
`argocd/config/features.yaml`, plus the CNPG and `app-homepage` directory rows),
and sops-secrets-operator (ADR-005, Terraform
`terraform/sops-secrets-operator.tf`) decrypts it into a Kubernetes `Secret`.
The live owner deployment has **20** such files. **19** live in the private
`k8s-homelab` repo: nine CNPG role/cluster Secrets under `argocd/<app>/`, nine
app Secrets under `argocd/apps/<app>/secrets/`, and
`argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml`
(`homepage/homepage-auth`). The remaining file is the consumer overlay
`terraform-k8s/overlay/homepage/sopssecret-homepage-mcp.enc.yaml` in
`homelab-infra` (`homepage/homepage-mcp`, `Replace=true`). The owner's live
Homepage Application is not a separate sync of
`argocd/apps/homepage/`: prod overrides `app-homepage` to that overlay. The
overlay remote-bases the `k8s-homelab` homepage kustomization, so live
`homepage-auth` still comes from
`argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml`. The overlay itself
has no `sopssecret-homepage-auth.enc.yaml`. This public repo only carries the
`*.yaml.example` templates (ADR-034 §4).

Two problems remain:

1. **The encrypted files must leave the code repo.** This repo is public, and
   the owner's encrypted files still live in the private `k8s-homelab` repo
   that Argo CD syncs. ADR-034 moves code here; the secrets need a private
   home that Argo CD does not have to read.
2. **Argo CD has to see the encrypted files today.** Because the operator
   consumes CRs, every encrypted file has to be synced by Argo CD from Git.
   A consumer cannot keep secrets in a separate repo without giving Argo CD
   access to it.

[eso-sops-provider](https://github.com/vymarkov/eso-sops-provider) is a
Kubernetes operator written for this: it clones `SopsSecret` files from any
Git host over HTTPS, decrypts them in process with age keys, and serves each
template to External Secrets Operator (ESO) through the ESO webhook provider.
ESO then writes the Kubernetes `Secret`. Argo CD never sees an encrypted file.

### Findings (checked 2026-12-18 / 2026-12-19)

- **ESO.** Open source under Apache-2.0
  ([repository](https://github.com/external-secrets/external-secrets)); the
  webhook provider used here is part of the open-source chart. Chart
  `external-secrets/external-secrets` from `https://charts.external-secrets.io`:
  `2.15.0` (released 2026-11-10, end of life 2026-12-18) and `3.0.0`
  (released 2026-12-18; the only supported minor on that date)
  ([stability and support](https://external-secrets.io/latest/introduction/stability-support/)).
  That page supports only the current minor.
- **ESO webhook provider** ([docs](https://external-secrets.io/latest/provider/webhook/)):
  - `url` can be templated with `{{ .remoteRef.key }}`; the host must stay literal.
  - Auth is headers templated from Secrets labelled
    `external-secrets.io/type: webhook` (or NTLM). ESO does not inject a
    ServiceAccount token and has no client certificates.
  - Server TLS trust via `caBundle` / `caProvider`.
  - A **404 is treated as "secret deleted"**; response bodies are capped at 10 MiB.
- **Manual resync:** changing an annotation, label or spec refreshes an
  `ExternalSecret`. The docs show `force-sync=<timestamp>`
  ([ExternalSecret API](https://external-secrets.io/latest/api/externalsecret/),
  [FAQ](https://external-secrets.io/latest/introduction/faq/)). ESO `2.15.0`
  and `3.0.0` define `AnnotationForceSync` as
  `external-secrets.io/force-sync`; that constant is the key a
  `ClusterExternalSecret` mirrors onto its `ExternalSecret`s.
- **eso-sops-provider** (Apache-2.0, API group
  `eso-sops-provider.vymarkov.github.io/v1alpha1`):
  - CRDs: cluster-scoped `ClusterGitRepository` and `AccessPolicy`, namespaced
    `GitRepository`. `ClusterGitRepository.spec` has `url`, `branch`,
    `gitTokenSecretRef`, `ageKeySecretRef`, `pollInterval`, `allowOwnNamespace`.
  - Reads **only** `SopsSecret` files; a secret's address is
    `<metadata.namespace>/<secretTemplates[].name>`. Its response is one JSON
    object, `{"data": map[string]string}`: `stringData` entries are merged
    over base64-decoded `data` entries. Only valid UTF-8 string values are
    supported; a non-UTF-8 value is rejected with HTTP 500. It **drops** the
    template's `type`, `labels` and `annotations` (ESO sets those on the
    target).
  - Clients authenticate with a ServiceAccount token (TokenReview, default) or
    a bearer token stored as a hash. It keeps serving the last good snapshot
    when Git or decryption fails; a file that breaks keeps its last good
    version. The API answers 404 for any authorized address it does not serve
    (never loaded or removed), 403 for an unauthorized caller or a subject with
    no matching `AccessPolicy`, and 503 before the first successful sync.
  - Chart values: `tls.secretName`, `httpPlain`, `forceSync` (default `true`),
    `secretsNamespace`.
  - **`v0.1.0` is released and signed** (2026-12-19: cosign-signed checksums and
    a signed tag commit). Its e2e suite passed locally against ESO `2.15.0` and
    `3.0.0` on k3s `v1.32.5`.
    An integration run on a DevPod k3d sandbox used provider commit
    `f7c2f19` (before the `v0.1.0` tag), ESO `2.15.0` and `httpPlain`. It
    cloned `k8s-homelab` `master` and read the 19 files then present there,
    including `homepage-auth`:
    `ClusterGitRepository` was `Ready` with 19 secrets; the materialized
    `homepage-auth` Secret SHA-256 matched `sops -d`; a cross-namespace read
    was refused (HTTP 403); a missing or bogus token got 401. That run did
    not include the consumer overlay file `homepage-mcp`.
- **Ownership.** sops-secrets-operator makes each `SopsSecret` the
  **controller owner** of the Secret it generates
  (`controllerutil.SetControllerReference` in
  [`sopssecret_controller.go`](https://github.com/isindir/sops-secrets-operator/blob/master/internal/controllers/sopssecret_controller.go)).
  So a default (cascading) delete of the CR deletes the Secret, and ESO cannot
  take the Secret over while that controller reference is still there (an
  object has at most one controller owner). The seven CNPG role templates carry
  `type: kubernetes.io/basic-auth` and the label `cnpg.io/reload: "true"`;
  every code-repo `SopsSecret`, including `homepage-auth`, and the Homepage
  overlay file `homepage-mcp` have
  `argocd.argoproj.io/sync-options: Replace=true`.
- **In-cluster access to a Tailscale Ingress** needs a `DNSConfig`
  nameserver, a CoreDNS stub for `ts.net`, and the Ingress annotation
  `tailscale.com/experimental-forward-cluster-traffic-via-ingress`, which makes
  pods reach the ingress proxy pod directly
  ([DNSConfig](https://tailscale.com/docs/kubernetes-operator/concepts/dnsconfig)).
  This repo already uses that hairpin pattern
  (`local.tailscale_ingress_annotations` in `terraform/locals.tf`,
  `DNSConfig` in `terraform/tailscale-dns.tf` gated by
  `tailscale_dnsconfig_enabled`, privileged PSA on `tailscale-system`).
  The reusable module does not install the CoreDNS `ts.net` stub:
  `examples/complete` adds it when `tailscale_dnsconfig_enabled` or
  `t3_relay_enabled` is on, and Talos CoreDNS forwarding is outside this
  module (`terraform/tailscale-dns.tf` only records that requirement).
- **Provider Secret handling.** Its controllers watch the Secrets that a
  repository references and re-read them; with `httpPlain: true` the pod
  mounts no Secret (the TLS volume is skipped), and the chart labels it
  "Development only". This ADR uses `httpPlain: false` in every environment:
  the provider mounts its TLS Secret and `certwatcher` reloads it in place,
  while the age-key and Git-token Secrets are read through the Kubernetes API.
  The chart's plain-HTTP Git webhook listener/Service on port 8080 is disabled
  in this deployment; D7 sets it off so no listener, Service or port is
  created while no webhook is used.

## Options considered

1. **Where the encrypted files live.**
   - A: the private consumer repo from ADR-034. Cost: secrets sit next to
     Terraform roots, tfvars and overlays, under the same access.
   - **B: a dedicated private repo that holds only `SopsSecret` files (chosen,
     D2).** Cost: one more repo, clone token and backup; ADR-034 §4 changes.
2. **What turns them into Secrets.**
   - Keep sops-secrets-operator and give Argo CD access to the private repo
     (an extra source per row). Cost: Argo CD still reads every encrypted
     file; the public default keeps the operator.
   - **ESO + eso-sops-provider (chosen, D1).** Cost: two new components, an
     `ExternalSecret` per Secret, and a one-time cutover.
   - Run both side by side. Cost: two writers per Secret; rejected.
   - Community `eso-sops-server` webhook backend. Rejected: decrypt sets a
     process-wide `SOPS_AGE_KEY`; Git is cloned at startup and again only
     through admin `GET /init`; served files must end in `.json`.
3. **How ESO reaches the provider API.**
   - **Cluster-internal Service over TLS with a Terraform-generated CA and
     server certificate (chosen, D7).** Cost: Terraform owns the CA lifetime
     and rotation; the private keys sit in Terraform state, unencrypted for
     now (D13); the SAN list must match the Service name.
   - Tailscale Ingress with a Let's Encrypt certificate (previous choice,
     replaced). Cost: the API becomes reachable on the tailnet (needs ACLs),
     one certificate per cluster and host, plain HTTP between the proxy and the
     pod, and `httpPlain`, which the chart marks development-only.
   - Serving the secrets API directly over plain HTTP with only a NetworkPolicy
     in front. Rejected: no TLS-terminating Ingress in front of the API, and
     NetworkPolicy is not enforced on prod (ADR-019).
4. **Cutover.**
   - Per app, one at a time. Cost: one step per Secret (20 on the owner's
     live deployment: 19 `k8s-homelab` files plus the Homepage overlay
     `homepage-mcp` file).
   - **One cutover release for every owner `SopsSecret` (chosen, D9).** Cost:
     one mistake hits every app; mitigated by orphan propagation and the revert
     window before release N+1 removes the old operator in D9.
   - New Secret names. Cost: every chart value and Reloader annotation changes.

## Decision

### Owner decisions (recorded 2026-12-19)

| # | Decision | Details |
|---|---|---|
| D1 | Default secret path | **ESO + eso-sops-provider** become the default for app Secrets. `examples/complete` uses that path with dummy secrets (D3). Public CI `examples/minimal` stays unchanged. Argo CD no longer applies `SopsSecret` CRs. The same paths (`secretsPath` of the seven app rows, the CNPG directory rows and the `app-homepage` directory row) now hold each app's `ExternalSecret` objects, with no secret material. On the owner's deployment `app-homepage` syncs the consumer overlay `terraform-k8s/overlay/homepage`, so that Application applies the Homepage `ExternalSecret`s, including `homepage-auth` and `homepage-mcp`. The per-namespace `SecretStore` and its identity live in the Argo bootstrap for namespaces guaranteed before the apps (for example `atuin`), or with the app in its private overlay for namespaces created later (D12). The public repo keeps the unencrypted `*.yaml.example` templates (ADR-034 §4); the private secrets repo holds only the encrypted `SopsSecret` files. sops-secrets-operator and its age key Secret stay installed through cutover release N and are removed in release N+1 (D9). |
| D2 | Secrets repo | A **new private repo that holds only `SopsSecret` files**. Its layout keeps the 19 `k8s-homelab` encrypted paths and filenames (`argocd/<app>/…`, `argocd/apps/<app>/secrets/…`, and `argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml`). The consumer-overlay file `sopssecret-homepage-mcp.enc.yaml` is copied as `argocd/apps/homepage/sopssecret-homepage-mcp.enc.yaml`. Live `homepage-auth` comes from the `k8s-homelab` homepage file that the overlay remote-bases; only one `homepage/homepage-auth` address is served. The consumer repo of ADR-034 keeps tfvars and non-secret overlays only; the Homepage overlay stops applying `SopsSecret`s. |
| D3 | Git host | The secrets repo is hosted on **Forgejo in a different cluster** from the one that consumes it, reachable over HTTPS. A Forgejo inside the consuming cluster would need its own Secrets before it could serve them (bootstrap and DR loop). The in-cluster Forgejo from ADR-043 is **not** the secrets host. This public ADR does not name the host, owner or repository: the consumer keeps the clone URL and the read-only token in its private SOPS file; Terraform reads them as variables and injects `spec.url` into the bootstrap `ClusterGitRepository` (D6, D8, D12). The host must be reachable over HTTPS from the consuming cluster and from k3d/DevPod. `examples/complete` clones dummy `SopsSecret` files from `examples/complete/secrets/` in this public repo, on the same revision Argo syncs. Public CI `examples/minimal` stays unchanged. |
| D4 | Migration of files | Before the provider is enabled, the **19** `k8s-homelab` encrypted files, including `argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml`, and the consumer-overlay file `sopssecret-homepage-mcp.enc.yaml` are copied **as is** into the secrets repo: no re-encryption with new values and no regenerated passwords (CNPG role password continuity, ADR-005). There is no overlay copy of `homepage-auth` to prefer. Copying uses a one-time write token that is not stored in Terraform, cluster Secrets, or this public repo, and is revoked after the push. Switching the live deployment's code source stays with ADR-034 Phase 5. |
| D5 | Install | Terraform `helm_release` for both, gated by one variable each, default `false`: ESO in namespace `external-secrets` (`create_namespace = true`; no separate namespace exception) and eso-sops-provider in `eso-sops-provider-system`. The provider namespace is a Terraform-owned namespace exception like `sops` (add it to `docs/best-practices/terraform-k8s.md`): its TLS, age-key and Git-token Secrets must exist before its Helm release. Both are operators with cluster-wide Secret access, not ADR-019 shared namespaces. Chart versions and image tags are pinned: ESO `3.0.0` (owner confirmation, 2026-12-19; the supported minor). The earlier 2026-12-19 record named `2.15.0`; that minor reached end of life on 2026-12-18. eso-sops-provider is pinned at its first signed release `v0.1.0` (released 2026-12-19, so the prerequisite is met). Terraform also creates the internal CA, the provider's server certificate and its `kubernetes.io/tls` Secret (D13). This is the same ADR-002 exception sops-secrets-operator has today: Secrets must exist before Argo CD syncs apps. |
| D6 | Bootstrap secrets | Terraform seeds two Secrets in `eso-sops-provider-system` from the consumer's private SOPS file: the age private key (`ageKeySecretRef`) and a **read-only** Forgejo token for the clone (`gitTokenSecretRef`). The same SOPS file holds the secrets-repo clone URL that Terraform injects into `ClusterGitRepository.spec.url`. The URL, age key and token end up in Terraform state, as the age key does today (accepted risk; D13 adds the 30-day token rotation alert). The one-time write token used to copy files (D4) is not part of this bootstrap. |
| D7 | Network and TLS | The provider polls Git (`pollInterval: 1m`); **no Git webhook** for now. ESO reaches the provider's secrets API at the **in-cluster Service** `https://eso-sops-provider-secrets.eso-sops-provider-system.svc:8443` over **TLS** (`httpPlain` stays `false` in every environment, k3d and prod). The server certificate's SAN list covers that name and the `.cluster.local` form (D13). No Tailscale Ingress, DNSConfig, CoreDNS stub or Let's Encrypt certificate is needed for this path, and nothing is exposed outside the cluster. TokenReview (D8) and the per-namespace `SecretStore` remain the access boundary. The provider chart exposes a value (for example `webhook.enabled`, default `false`) that disables its plain-HTTP Git webhook listener/Service on port 8080; with it off no listener, Service or port is created while no webhook is used. The chart's example NetworkPolicy is not an enforced boundary on prod (ADR-019), so it stays off by default. |
| D8 | Access | One `ClusterGitRepository` for the secrets repo with `allowOwnNamespace: true`; its manifest lives in the Argo bootstrap and its `spec.url` is injected from a Terraform variable (D3, D12). Each app namespace gets a ServiceAccount, a `kubernetes.io/service-account-token` Secret labelled `external-secrets.io/type: webhook`, and its own `SecretStore` (defined in the bootstrap for namespaces guaranteed before the apps, or with the app in its private overlay for namespaces created later, D12); the provider authenticates it with TokenReview. A namespace can read only its own templates. |
| D9 | Cutover | **One cutover release (N)** switches every live Secret from D4: the 19 `k8s-homelab` Secrets, including `homepage-auth`, and the Homepage overlay Secret `homepage-mcp`. Because the operator is the controller owner of every generated Secret, the `SopsSecret` CRs are removed **with orphan propagation**: for release N the Git ApplicationSet template (or generated Application manifests) for the affected Applications (the seven app rows with `secretsPath`, the CNPG directory rows, and `app-homepage`, including its consumer overlay) temporarily sets `Force=true` and `PrunePropagationPolicy=orphan`; it also shortens `refreshInterval` for the new `ExternalSecret`s (for example `1m`) during the cutover. This strips the old controller ownerReference; only then can each `ExternalSecret` (`creationPolicy: Owner`) take over the existing Secret by name. ESO does not retry immediately when it encounters another controller's ownerReference: it marks the `ExternalSecret` `Failed` and requeues only on the next refresh interval or annotation/spec event, so the short refresh interval (or an explicit force-sync) is required after the orphan prune. sops-secrets-operator and its age key Secret stay installed through release N so a revert during the cutover release restores the old path; release N+1 restores normal syncOptions/refreshInterval and removes the operator and age key. Both cutover and rollback are proved on k3d. |
| D10 | Secret shape | Secret names and keys do not change, so app values and **Reloader annotations (ADR-015) stay as they are**. The seven CNPG role Secrets set `type: kubernetes.io/basic-auth` and label `cnpg.io/reload: "true"` through `spec.target.template` on their `ExternalSecret`. The two new operators need **no Reloader annotations**: `httpPlain` is `false` in every environment, so the provider mounts its TLS Secret and `certwatcher` reloads it in place; it watches the age-key and Git-token Secrets it references through the Kubernetes API, and ESO reads its auth Secrets through the API. |
| D12 | SecretStores in the bootstrap | SecretStore objects live in two places (hybrid, owner decision 2026-12-19): for namespaces guaranteed before the ApplicationSets (for example `atuin`, created by `argocd/bootstrap/namespaces.yaml`, or Terraform-created namespaces), the per-namespace `ServiceAccount`, token Secret and `SecretStore` (named `eso-sops`) live in `argocd/bootstrap/secretstores.yaml` and sync with the `root` Application in wave `-1`, before any ApplicationSet app and its `ExternalSecret`s; the k3d profile inherits them through its bootstrap base. For namespaces created later or conditionally (for example `postgresql`, whose namespace exists only when `cloudnative_pg_enabled` or `postgresql_backup_secret_enabled` is on), the same three objects live with the app in its private consumer overlay and sync with that app; `argocd/bootstrap/namespaces.yaml` and `secretstores.yaml` do not list them. The `url` host is the **literal in-cluster Service name** (identical in every cluster, so Git carries it as is). The trust anchor differs per cluster: Terraform adds one kustomize patch to `root` (`spec.source.kustomize.patches`, the mechanism that already carries ADR-035 cluster parameters in `terraform/argocd.tf`) that sets `spec.provider.webhook.caBundle` (base64 of the CA from D13) on every bootstrap `SecretStore`; per-app stores get the same `caBundle` through a kustomize patch in the private consumer overlay. The bootstrap `ClusterGitRepository` also lives in the Argo bootstrap and gets its Forgejo `spec.url` injected from a Terraform variable by the root patch. Owner decision, 2026-12-19 (CA delivery via inline `caBundle` patches, not `caProvider`). |
| D13 | Internal TLS and certificate lifecycle | Terraform creates a **CA** (self-signed, **10 years**, owner confirmation 2026-12-19) and the provider's **server certificate** (signed by that CA, **1 year**, owner decision 2026-12-19). The server certificate's SAN covers `eso-sops-provider-secrets.eso-sops-provider-system.svc` and `eso-sops-provider-secrets.eso-sops-provider-system.svc.cluster.local`. Its key and certificate go into the `kubernetes.io/tls` Secret that the chart reads (`tls.secretName`); the CA goes into every `SecretStore` as `caBundle` (D12). **Renewal:** a `time_rotating` resource with `rotation_days` below 365 (for example 300) plus `tls_locally_signed_cert` with `early_renewal_hours` makes a `terraform apply` reissue the server certificate before it expires; the provider reloads it without a restart (`certwatcher`, `cmd/main.go`). Renewal still needs an operator (or automation) to run `terraform apply`. **Server rotation does not touch `caBundle`:** only the TLS Secret changes, because the CA stays the same. **CA rotation (about every 10 years)** is a three-phase runbook, not one atomic apply: (1) add the new CA to the trust bundle while keeping the old CA trusted (`caBundle` carries old+new in both the root patch and every per-app overlay patch, synced to all stores); (2) issue the provider's server certificate from the new CA and update the TLS Secret; (3) remove the old CA from every `caBundle` after all stores validate the new server certificate. **Rebuilt or new clusters** get a new CA from Terraform, so their `caBundle` differs; nothing is copied between clusters. Owner decision 2026-12-19: **Terraform state is not encrypted for now**; the CA key, server key, age key, secrets-repo clone URL and read-only Forgejo token stay in state in clear text, and this risk is accepted and documented in Consequences. A rotation runbook (server, CA and Forgejo token) and 30-day alerts for server-certificate expiry and Forgejo-token rotation are required before prod. |
| D11 | k3d sandbox | The sandbox clones the **same** secrets repo with the same key, as it decrypts the same files today. Separate sandbox secrets are a later, separate decision. |

### Shape of the objects (illustrative)

```yaml
apiVersion: eso-sops-provider.vymarkov.github.io/v1alpha1
kind: ClusterGitRepository
metadata:
  name: secrets-repo
spec:
  url: https://<forgejo-host>/<owner>/<secrets-repo>.git   # Terraform variable from consumer SOPS -> bootstrap patch
  branch: main
  pollInterval: 1m
  allowOwnNamespace: true
  gitTokenSecretRef: {name: secrets-repo-token, key: token}
  ageKeySecretRef: {name: secrets-repo-age-key, key: keys.txt}
---
# Example of the per-namespace objects (D12). For a bootstrap-guaranteed
# namespace they live in argocd/bootstrap/secretstores.yaml with sync-wave
# "-1"; for a namespace created later, such as postgresql, they live in the
# app's private overlay without a bootstrap wave.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: eso-sops-reader
  namespace: postgresql
  annotations: {argocd.argoproj.io/sync-wave: "-1"}
---
apiVersion: v1
kind: Secret
type: kubernetes.io/service-account-token
metadata:
  name: eso-sops-reader-token
  namespace: postgresql
  labels: {external-secrets.io/type: webhook}
  annotations:
    kubernetes.io/service-account.name: eso-sops-reader
    argocd.argoproj.io/sync-wave: "-1"
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: eso-sops
  namespace: postgresql
  annotations: {argocd.argoproj.io/sync-wave: "-1"}
spec:
  provider:
    webhook:
      url: 'https://eso-sops-provider-secrets.eso-sops-provider-system.svc:8443/v1/secrets/{{ $p := splitList "/" (.remoteRef.key | replace "%2F" "/") }}{{ index $p 0 }}/{{ index $p 1 }}'
      # Placeholder: the Terraform root patch sets the CA of the provider's
      # server certificate on every bootstrap SecretStore; the private overlay
      # patch sets it on per-app SecretStores (D12, D13).
      caBundle: "<base64 CA from Terraform>"
      headers:
        Authorization: 'Bearer {{ print .auth.token }}'
      secrets:
        - name: auth
          secretRef: {name: eso-sops-reader-token, key: token}
      result:
        jsonPath: "$.data"
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: postgresql-atuin-role
  namespace: postgresql
spec:
  refreshInterval: 1h
  secretStoreRef: {kind: SecretStore, name: eso-sops}
  target:
    name: postgresql-atuin-role
    creationPolicy: Owner
    template:
      type: kubernetes.io/basic-auth
      metadata:
        labels:
          cnpg.io/reload: "true"
  dataFrom:
    - extract: {key: postgresql/postgresql-atuin-role}
```

The provider (chart `forceSync`, default `true`) writes
`reconcile.external-secrets.io/force-sync` on `ExternalSecret`s whose
referenced keys changed in Git. That key is not ESO's
`external-secrets.io/force-sync`. ESO refreshes an `ExternalSecret` when an
annotation changes, so a long `refreshInterval` is enough for ordinary key
changes; the D9 cutover release separately shortens `refreshInterval` because
ownerReference adoption is not triggered by this annotation.

### Not applicable

- **Database:** none; the provider keeps no state (single replica).
- **Human login / OIDC:** neither component has a UI or user login, so Pocket ID
  does not apply.

## Consequences

- **The public repo carries no encrypted material and no secrets source.** It
  ships the Terraform module, the `ExternalSecret`/`SecretStore` manifests and
  the `*.yaml.example` templates; each consumer points the
  `ClusterGitRepository` at their own private repo. The ADR-034 exception
  (2026-12-19) allows dummy `SopsSecret` files in `examples/complete/secrets/`,
  encrypted to a dedicated uncommitted age key.
- **`examples/complete` uses the new default.** It enables ESO and
  eso-sops-provider, reads dummy secrets from this public repo, and leaves
  sops-secrets-operator off. Public CI `examples/minimal` still uses the
  operator. A consumer's private Forgejo host must be reachable over HTTPS
  from the consuming cluster and from k3d/DevPod; the clone URL plus
  read-only token live in the consumer's private SOPS file.
- **Two new operators, one in-cluster API over TLS.** The API is reachable only
  inside the cluster; TokenReview and the per-namespace stores are the access
  boundary.
- **Certificate lifecycle is ours (D13).** The server certificate lasts one
  year, and expiry stops ESO's reads. The rotation runbook and an alert 30 days
  before expiry are part of the implementation PR; renewal still needs someone
  to run `terraform apply`. CA rotation updates every `SecretStore` (bootstrap
  root patch and per-app overlay patches) in three phases, so the CA lasts ten
  years.
- **Terraform state holds the CA key, the server key, the age key, the
  secrets-repo clone URL and the read-only Forgejo token in clear text**
  (D6, D13, accepted for now). Anyone who can read the state can decrypt the
  secrets repo, clone it read-only or impersonate the provider. This is the
  largest known risk of this ADR and is recorded as accepted, not solved.
- **New dependency on the Forgejo cluster.** If it is down, the provider keeps
  serving its last good snapshot and existing Secrets stay; new Secrets or
  changes wait. Its own backups now protect every app Secret.
- **Secrets propagate in 1–2 minutes** (poll interval plus resync), not on push.
- **Big-bang cutover risk.** A cascading `SopsSecret` delete would remove
  every generated Secret at once, including `homepage-auth` and the overlay
  Secret `homepage-mcp` (the operator is their controller owner). D9 uses orphan propagation, sets a
  short refresh interval for release N and keeps the old operator through
  release N; release N+1 removes it. The k3d run proves cutover and rollback
  before prod.
- **ESO and provider upgrades become platform work**, pinned in Terraform like
  sops-secrets-operator was.
- **The sandbox still holds prod secrets** (D11), as it does today.
- **SecretStores are split between the bootstrap and app overlays (D12).** A
  namespace guaranteed by the bootstrap needs a bootstrap edit besides its
  `ExternalSecret`s; a namespace created later (such as `postgresql`) keeps its
  ServiceAccount, token Secret and SecretStore with the app in the private
  overlay, and its `caBundle` comes from the overlay patch. A plain
  `kubectl apply` of `argocd/root-app.yaml` drops Terraform's patch, so the
  bootstrap stores have no `caBundle` and report a certificate error until the
  next `terraform apply`; per-app stores retain theirs from the overlay. On a
  fresh cluster a store reports not ready until the provider answers; ESO
  re-validates on its own.
- **ADR-005 is superseded after the D9 cutover completes in release N+1. ADR-034 §4 is amended** when
  this ADR is accepted. Both files get a pointer to this one in the
  implementation PR.

## Test plan

Proved on a k3d sandbox per the
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md)
skill; evidence goes in the implementation PR.

1. Terraform plan shows ESO and eso-sops-provider releases, the two bootstrap
   Secrets, the CA and server certificate, and the TLS Secret, and **no**
   replace or destroy of an existing namespace or Secret.
2. `ClusterGitRepository` is `Ready` with the expected commit and one template
   per copied file: the 19 `k8s-homelab` files, including `homepage-auth`, plus
   the Homepage overlay file `homepage-mcp` (20 total on the owner deployment);
   no duplicate `homepage/homepage-auth` address is served.
3. From an ESO pod, `https://eso-sops-provider-secrets.eso-sops-provider-system.svc:8443/v1/secrets/<ns>/<name>`
   with that namespace's ESO auth token returns the template's merged `data`
   map and validates against the Terraform CA. The same request with the server
   certificate's SAN absent from the name (for example by a second
   hostname) is refused. (`/healthz` is on the controller-runtime probe port
   8081, which the secrets Service does not expose.)
4. Before cutover: operator-generated Secrets carry a controller
   `ownerReference` to their `SopsSecret`; after the cutover sync they carry
   the `ExternalSecret` as controller instead.
5. Cutover sync: every Secret from D4 (19 `k8s-homelab` Secrets, including
   `homepage-auth`, plus the Homepage overlay Secret `homepage-mcp`) keeps its name,
   `resourceVersion` history shows no deletion, and each value matches `sops -d`
   of its file (hash comparison, no values in logs).
6. The seven CNPG role Secrets have `type: kubernetes.io/basic-auth` and `cnpg.io/reload`;
   each CNPG role still logs in; Pocket ID, Atuin, Coder, Backstage,
   OneTimeSecret, Vaultwarden, Forgejo and Homepage pods stay `Ready`.
7. Change one value of an app Secret in a Reloader-watched namespace
   (`homepage`, `platform-apps`, `atuin`, `coder`, `pocket-id`,
   `vaultwarden`): the Secret updates within two poll intervals and Reloader
   rolls the workload.
8. A `SecretStore` in namespace A asking for a template of namespace B gets 403.
9. Revert the cutover PR during the release-N window, before release N+1 removes
   the operator: the old operator path restores the Secrets.
10. After the first `root` sync on a fresh cluster, every bootstrap `eso-sops`
    SecretStore exists before its app syncs, has a non-empty `caBundle` from
    the root patch, and turns `Ready` once the provider answers; a conditional
    namespace such as `postgresql` gets its `eso-sops` objects with its overlay
    and a non-empty `caBundle` from the overlay patch.
11. From a pod in another namespace without a valid token, the provider
    Service answers 401.
12. Certificate expiry drill: a server certificate with a near expiry date is
    detected by the alert and rotated by the runbook without a cutover.
13. CA rotation drill follows the three D13 phases: old+new CA trusted in every
    store, server certificate rotated to the new CA, old CA removed.
14. A `SopsSecret` template containing a non-UTF-8 binary value receives HTTP
    500 from the provider; the limitation is recorded.
15. Release N+1 restores normal syncOptions and `refreshInterval`, removes
    sops-secrets-operator and its age key Secret, and closes the rollback
    window.
16. No Git webhook listener, Service or port 8080 is created while webhooks are
    disabled.

The implementation PR also carries the consumer rollout plan
`docs/rollouts/ADR-052-eso-sops-provider.md` (writing-an-adr step 5): copying
the files to a private repo, the new SOPS values, the certificate bootstrap, the cutover sync and the rollback.
