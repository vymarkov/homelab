# Runbook: eso-sops-provider certificates and Git token (ADR-052)

Terraform owns the CA, the server certificate, and the bootstrap Secrets.
Renewal still needs `terraform apply` from the consumer root module.

## Server certificate (1 year)

Terraform reissues the server certificate when `time_rotating.eso_sops_server`
fires (`rotation_days = 300`) or when `early_renewal_hours` (720) is reached
on the next apply. The provider reloads the TLS Secret in place.

1. From the consumer root: `terraform plan`, then `apply`.
2. Confirm Secret `eso-sops-provider-system/eso-sops-provider-secrets-api-tls`
   has a new `resourceVersion`.
3. Confirm bootstrap `SecretStore` objects stay `Ready`.
4. Alert 30 days before `eso_sops_provider_server_cert_not_after`.

Server rotation does not change `caBundle`.

## CA rotation (about every 10 years)

Three applies, not one:

1. Keep the current signing CA. Put the new CA PEM in
   `eso_sops_additional_ca_pems` and apply so every `caBundle` trusts old+new.
   Sync until every `SecretStore` is `Ready`.
2. Set `eso_sops_ca_cert_pem` and `eso_sops_ca_key_pem` to the new CA, keep
   the old CA PEM in `eso_sops_additional_ca_pems`, and apply. The server
   certificate and TLS Secret now come from the new CA.
3. Empty `eso_sops_additional_ca_pems` and apply after stores validate the new
   server certificate. Leave the CA override in place; the generated CA
   resource stays unused.

A rebuilt cluster gets a new CA from Terraform. Do not copy CA material
between clusters.

## Forgejo read token (30 days)

Rotate `secrets_repo.read_token` in the consumer SOPS file, apply Terraform,
and confirm `ClusterGitRepository/secrets-repo` stays `Ready`. The one-time
write token used to copy files is not stored here.

## Drill

On k3d, apply with a short-lived server certificate only in a throwaway
root, confirm the expiry output, then rotate with this runbook. Do not
recreate the sandbox cluster.
