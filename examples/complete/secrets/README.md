# Dummy SopsSecrets for `examples/complete`

These files are dummy `SopsSecret`s for the public k3d example (ADR-034
exception, owner, 2026-12-19). They are not production secrets.

- Encrypted to a **separate** age key at `examples/complete/secrets/age.key`.
- That private key is gitignored. Never commit it.
- Exception: `sopssecret-litellm.enc.yaml` may hold owner-set, sandbox-only
  third-party keys (ADR-047; spec Q1 A). They are real keys: use dedicated,
  revocable ones.
- `argocd/` still ships only unencrypted `*.yaml.example` templates.
- Recreate the set with `just dummy-secrets-init` only when no dummy
  `*.enc.yaml` is present. Do not delete a single file and re-run: its partner
  role/URI password would no longer match.
