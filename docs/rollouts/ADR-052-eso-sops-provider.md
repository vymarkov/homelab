# ADR-052 rollout — ESO + eso-sops-provider

- ADR: [ADR-052](../decisions/ADR-052-eso-sops-provider.md) (stays Proposed
  until the owner accepts it)
- Implementation branch: `feat/adr-052-eso-sops`
- Target: release N (cutover). Release N+1 removes sops-secrets-operator.

## Scope

Public module flags default off. `examples/complete` enables ESO and
eso-sops-provider with `eso_sops_cutover = true` (its operator is off) and
reads dummy secrets from this public repo.
A consumer still keeps encrypted files in a private secrets repo.
This public document uses placeholders only.

## Prerequisites

- Signed eso-sops-provider chart `0.1.2` / image `v0.1.2`
  ([PR #5](https://github.com/vymarkov/eso-sops-provider/pull/5),
  release [v0.1.2](https://github.com/vymarkov/eso-sops-provider/releases/tag/v0.1.2)).
  Default `webhook.enabled: false` creates no Git webhook Service or port 8080.
- Consumer SOPS keys `secrets_repo.clone_url` and `secrets_repo.read_token`.
- Age private key already used by sops-secrets-operator.
- Consumer overlay for `postgresql` SecretStore objects from
  `argocd/eso/postgresql/`, with `caBundle` patched to the cluster CA.
- Homepage overlay: `app-homepage` keeps syncing the consumer overlay through
  `argocd_app_source_overrides`; the ApplicationSet keeps that source path
  after cutover (it never swaps in `argocd/apps/homepage-eso` for an app with
  a source override). Before step 6 the overlay must remote-base
  `argocd/apps/homepage-eso` (already includes the `homepage-mcp`
  ExternalSecret) and keep the MCP component. Do not add a second
  `homepage-mcp` object. Stop applying `sopssecret-homepage-mcp`.

## Upgrade (release N)

1. Keep `sops_secrets_operator_enabled = true`.
2. Set `external_secrets_enabled = true` and `eso_sops_provider_enabled = true`.
3. Pass clone URL and read token from consumer SOPS. Never put them in the
   public repo.
4. `terraform plan` from the consumer root. Expect ESO, provider, CA, TLS
   Secret, bootstrap Secrets, and a root path change to the `*-eso`
   kustomize directory. Stop if the plan replaces or destroys an Ingress,
   Namespace, or `ts-*` proxy.
5. Apply. The provider Helm release does not wait for Ready: the chart
   stays unready until a repository syncs. Root switches to the `*-eso`
   kustomize directory, which adds the SecretStores and
   `ClusterGitRepository`. `secretsBackend` stays `sops`: every Application
   keeps its SopsSecret path and the operator stays the writer. Wait until
   `ClusterGitRepository/secrets-repo` is `Ready`.
6. Set `eso_sops_cutover = true` and apply. One apply sets
   `secretsBackend=eso` and `esoSopsCutover=true`, so the Applications switch
   to ExternalSecret paths and orphan-prune the `SopsSecret`s together
   (`Force=true`, `PrunePropagationPolicy=orphan`). Apps with a source
   override (the prod `app-homepage`) keep their overlay path, which must
   already remote-base `homepage-eso`. Confirm each live Secret keeps its
   name and value hash.
7. Leave the old operator installed until release N+1.

## Rollback (release N window)

1. To return to SopsSecrets while keeping ESO installed, set
   `eso_sops_cutover = false` and apply: Applications go back to their
   SopsSecret paths while the operator is still installed. To remove ESO as
   well, also set both ESO flags `false`.
2. Apply. With the ESO flags still on, root stays on the `*-eso` path and
   Applications return to their SopsSecret paths. With both ESO flags off,
   root returns to the pre-ESO path. The operator recreates controller
   ownerReferences.
3. If root stays `Progressing` on deletion of an `ExternalSecret` or
   `ClusterGitRepository`, the operator that owns the finalizer is already
   gone. Remove that finalizer, then wait until the SopsSecrets are Healthy.
   Chart uninstall can leave ESO and provider CRDs.

## Release N+1

Restore normal sync options, set ExternalSecret refresh if desired, then set
`sops_secrets_operator_enabled = false` and remove the operator age Secret.
