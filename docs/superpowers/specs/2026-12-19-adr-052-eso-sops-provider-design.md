# ADR-052 implementation — design

Date: 2026-12-19. Status: **owner go to implement (2026-12-19); ADR-052 stays Proposed**.
Implements [ADR-052](../../decisions/ADR-052-eso-sops-provider.md) D1–D13.
Plan: [2026-12-19-adr-052-eso-sops-provider.md](../plans/2026-12-19-adr-052-eso-sops-provider.md).
ADR PR: https://github.com/vymarkov/homelab/pull/12.

## Intent

Ship the public module and GitOps objects so a consumer can install ESO +
eso-sops-provider, materialize app Secrets from a private secrets repo, and
cut over from sops-secrets-operator without changing Secret names or keys.
`examples/complete` uses ESO with dummy secrets. Public CI `examples/minimal` stays unchanged. Prod stays off
until the owner enables the new flags.

## Goals

- Terraform `helm_release` for ESO `3.0.0` and eso-sops-provider, each gated
  by its own `_enabled` variable (default `false`).
- Internal CA (10 years) and server certificate (1 year) with SANs
  `eso-sops-provider-secrets.eso-sops-provider-system.svc` and
  `eso-sops-provider-secrets.eso-sops-provider-system.svc.cluster.local`.
- Bootstrap Secrets: age key and read-only Git token in
  `eso-sops-provider-system`; clone URL injected into `ClusterGitRepository`.
- Hybrid SecretStores, per-namespace ServiceAccount + token Secret, and
  `ExternalSecret` objects whose names and keys match today's templates.
- `examples/complete` enables ESO and eso-sops-provider and reads dummy
  secrets from `examples/complete/secrets/`.
- Public files never name the private Forgejo host, owner or repository.

## Non-goals

- Accepting ADR-052.
- Switching public CI `examples/minimal` to the new default.
- Separate sandbox secrets (D11).
- Release N+1 (remove sops-secrets-operator) in this PR.
- Encrypting Terraform state (D13 accepted risk).
- Naming or storing the one-time write token used to copy files (D4, done).

## Facts checked 2026-12-19 that change how

| # | ADR text | Found | Resolution |
| --- | --- | --- | --- |
| R1 | D1: the same paths hold `ExternalSecret`s; D3: examples keep the operator | Public directories still apply consumer `*.enc.yaml` `SopsSecret`s. Putting both kinds in one directory would make two writers. | Cluster value `secretsBackend` (`sops` default, `eso` only when both new flags and `eso_sops_cutover` are on). ApplicationSet picks ExternalSecret paths only when `secretsBackend=eso` and `esoSopsCutover=true`; otherwise SopsSecret paths. |
| R2 | D5: pin provider `v0.1.0`; D7: chart disables Git webhook | Chart `0.1.0` always opened port 8080. [PR #5](https://github.com/vymarkov/eso-sops-provider/pull/5) is merged and signed release `v0.1.2` / chart `0.1.2` defaults `webhook.enabled: false` and passes `--git-webhook-addr=off`. | Pin chart `0.1.2` / image `v0.1.2`. Terraform values keep `webhook.enabled: false` and `httpPlain: false`. |
| R3 | D12: SecretStores and `ClusterGitRepository` live in the Argo bootstrap | Public clusters without ESO/provider CRDs would fail `root` if those CRs always sync. Argo CD Application `kustomize` cannot add resources. | Files live under `argocd/bootstrap/eso-sops/`. When both new flags are on, Terraform points `root` at `argocd/bootstrap-eso` (prod) or `argocd/profiles/k3d-eso`, each of which includes the current bootstrap plus `eso-sops`. |
| R4 | D8: TokenReview + own namespace | `ClusterGitRepository.spec.allowOwnNamespace: true` lets a TokenReview client read only its own namespace without an `AccessPolicy`. | No `AccessPolicy` objects. Cross-namespace read is HTTP 403. |
| R5 | D6: URL and token from consumer SOPS | Owner consumer SOPS already has `secrets_repo.clone_url` and `secrets_repo.read_token`. | Module variables `secrets_repo_clone_url` and `secrets_repo_read_token`. Public examples do not pass them. |
| R6 | Live code source is still private `k8s-homelab` | Owner `terraform-k8s` pins `argocd_github_repo_url` to that repo at `v0.16.0`. | This PR implements the public module. Owner consumer overlay, flag flips and code-source switch stay in the rollout plan. |
| R7 | D9 shortens `refreshInterval` only during release N | Child Applications do not inherit root kustomize patches, so a cutover-only interval needs a second manifest set. | This PR sets every `ExternalSecret` `refreshInterval` to `1m`. Release N+1 may raise it. |

## Architecture

```text
Consumer SOPS ──► Terraform
                    │ helm_release ESO (ns external-secrets, create_namespace)
                    │ helm_release eso-sops-provider (ns eso-sops-provider-system)
                    │ CA + server cert → Secret eso-sops-provider-secrets-api-tls
                    │ Secret secrets-repo-age-key, secrets-repo-token
                    │ root path: bootstrap-eso when flags on; patch caBundle + spec.url
                    ▼
Argo root ──► ClusterGitRepository secrets-repo (poll 1m, allowOwnNamespace)
           ──► per-ns SA eso-sops-reader, token Secret, SecretStore eso-sops
App / CNPG Applications ──► ExternalSecret (creationPolicy Owner)
ESO ──TLS──► https://eso-sops-provider-secrets.eso-sops-provider-system.svc:8443
Provider ──HTTPS poll──► private secrets repo (SopsSecret files only)
```

`httpPlain` stays `false`. Git webhook listener stays off once the chart
supports it. Chart NetworkPolicy stays off.

## Objects and names

| Object | Name / location |
| --- | --- |
| ESO namespace | `external-secrets` |
| Provider namespace | `eso-sops-provider-system` (Terraform-owned; namespace exception) |
| Secrets API Service | `eso-sops-provider-secrets:8443` (release name `eso-sops-provider`) |
| TLS Secret | `eso-sops-provider-secrets-api-tls` keys `tls.crt`, `tls.key` |
| Age Secret | `secrets-repo-age-key` key `keys.txt` |
| Git token Secret | `secrets-repo-token` key `token` |
| ClusterGitRepository | `secrets-repo`, branch `main`, `pollInterval: 1m` |
| Reader SA / token / store | `eso-sops-reader`, `eso-sops-reader-token`, `eso-sops` |
| Bootstrap namespaces | `atuin`, `pocket-id`, `homepage`, `vaultwarden`, `coder`, `platform-apps` |
| Overlay namespace | `postgresql` (created only when CNPG or backup Secret is on). k3d profile `k3d-eso` includes `argocd/eso/postgresql` because the sandbox has no consumer overlay. |

Git `ClusterGitRepository.spec.url` is the placeholder
`https://example.invalid/secrets.git`. Terraform replaces it. The
placeholder is not a real host.

SecretStore webhook URL (literal host, ADR illustrative template):

```text
https://eso-sops-provider-secrets.eso-sops-provider-system.svc:8443/v1/secrets/{{ $p := splitList "/" (.remoteRef.key | replace "%2F" "/") }}{{ index $p 0 }}/{{ index $p 1 }}
```

`caBundle` in Git is empty; the root patch (bootstrap stores) or the
consumer overlay patch (`postgresql`) sets the base64 CA.

## ExternalSecret inventory

One `ExternalSecret` per current template. `target.name` equals the
template Secret name. `dataFrom.extract.key` is `<namespace>/<name>`.
CNPG roles set `target.template.type: kubernetes.io/basic-auth` and label
`cnpg.io/reload: "true"`. `refreshInterval` is `1m` (R7).

| Namespace | ExternalSecret / target |
| --- | --- |
| `atuin` | `atuin-db` |
| `pocket-id` | `pocket-id-db`, `pocket-id-encryption` |
| `vaultwarden` | `vaultwarden-db` |
| `platform-apps` | `backstage-env`, `forgejo-db`, `forgejo-admin`, `onetimesecret` |
| `coder` | `coder-db-url` |
| `homepage` | `homepage-auth` and `homepage-mcp` (`homepage-eso`; k3d has no consumer overlay). Prod overlay remote-bases `homepage-eso` and must not add a second `homepage-mcp`. |
| `postgresql` | `postgresql-app`, `postgresql-superuser`, seven `postgresql-*-role` Secrets |

Public repo keeps every `sopssecret-*.yaml.example`. Encrypted files stay
out of this repo.

## Terraform variables

| Variable | Default | Notes |
| --- | --- | --- |
| `external_secrets_enabled` | `false` | ESO Helm release |
| `eso_sops_provider_enabled` | `false` | Provider namespace, TLS, bootstrap Secrets, Helm release |
| `eso_sops_cutover` | `false` | Release N: requires both ESO flags; switches paths to ExternalSecrets (`secretsBackend=eso`) and orphan-prunes SopsSecrets (`Force=true`, `PrunePropagationPolicy=orphan`) in the same apply; ExternalSecret `refreshInterval: 1m` |
| `secrets_repo_clone_url` | `""` | Required non-empty when provider is on |
| `secrets_repo_read_token` | `""` | Sensitive; required when provider is on |
| `eso_sops_additional_ca_pems` | `[]` | Extra CA PEMs in every `caBundle` during D13 rotation |
| `eso_sops_ca_cert_pem` / `eso_sops_ca_key_pem` | `""` | Optional signing CA override for D13 phase 2 |
| `sops_age_private_key` | existing | Reused for `secrets-repo-age-key` while both operators can be on |

Provider on requires ESO on, a non-empty age key, clone URL and token.
Both new flags on install ESO and the provider and point `root` at the `*-eso`
bootstrap directory (SecretStores, `ClusterGitRepository`); `secretsBackend`
stays `sops`, so Applications keep SopsSecret paths. Only `eso_sops_cutover`
sets `secretsBackend=eso`. `examples/complete` removes the operator, so it sets
both flags and `eso_sops_cutover = true`.

Add `hashicorp/time` `~> 0.12` for `time_rotating` (`rotation_days = 300`).
Reuse `hashicorp/tls` `~> 4.1`. Server cert `early_renewal_hours = 720`.
CA `validity_period_hours = 87600`. Server `validity_period_hours = 8760`.

## Cutover (this PR = release N shape)

When `eso_sops_cutover` is true, Terraform sets `secretsBackend=eso` and
`esoSopsCutover=true` together. The ApplicationSet template switches to
`esoSecretsPath` / `esoSourcePath` only when both hold, and adds `Force=true` and
`PrunePropagationPolicy=orphan` on the seven `secretsPath` apps, the CNPG
directory rows, and `app-homepage` in the same render, so the path switch and
the orphan prune cannot happen in separate applies. An app whose generator item
has a non-empty `sourceRepoUrl` (the prod `app-homepage` through
`argocd_app_source_overrides`) keeps its `sourcePath`; the consumer overlay
remote-bases `argocd/apps/homepage-eso`. Without a source override (k3d, public
default) `app-homepage` uses `argocd/apps/homepage-eso`. Every ExternalSecret
in this PR already carries `refreshInterval: 1m` (R7). This PR ships the machinery; the owner
turns `eso_sops_cutover` on for the cutover apply.

`sops_secrets_operator_enabled` stays independently true through release N.

## Alerts and runbook

`docs/runbooks/eso-sops-provider.md` covers server-certificate renewal,
three-phase CA rotation, and Forgejo token rotation. Terraform outputs
`eso_sops_provider_server_cert_not_after` so a consumer can alert 30 days
before expiry. Token-rotation alert is a consumer calendar/alert on the
SOPS token age; the module cannot see Forgejo.

## Test plan mapping

ADR tests 1–3, 8, 10–11, 16 run on a consumer cluster with the new flags.
Tests 4–7 and 9 need the owner's encrypted files and a cutover. Tests 12–13
are runbook drills. Test 14 is recorded as a provider limitation. Test 15
is release N+1. `examples/complete` k3d proves the public example on ESO
with dummy secrets. A consumer cutover still uses the owner's private
secrets repo; clone URL and token come from owner SOPS, never from this
public repo.
