# Agent notes: writing ADRs

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## Architecture Decision Records (ADRs)

ADRs live in `docs/decisions/`. When writing or updating an ADR:

- **License / edition gate:** Before an ADR depends on a product feature,
  confirm it exists on the **edition this lab runs** (vendor docs/pricing).
  Record edition + source in Context. Higher tier only → defer, or an
  explicit upgrade exception. **Coder:** CE = one external auth provider;
  multiple need Premium — see [external auth](https://coder.com/docs/admin/external-auth).

When writing or updating an ADR for an app that mounts Secrets or ConfigMaps:

- **Require Reloader annotations** (ADR-015) in Decision/Acceptance — list
  every Secret/ConfigMap name on the workload metadata; note the namespace is
  already watched (`homepage` / `platform-apps`) or document why Reloader is
  out of scope. Do not leave “manual rollout restart” as the default path.

When writing or updating an ADR for an app that needs authentication:

- **Consider OIDC up front** (Pocket ID) in Decision/Consequences even if
  deferred — record that it was evaluated.
- **Lab IdP + deploy order:** Pocket ID on shared CNPG; keep OIDC apps
  disabled until IdP is Healthy; consumers wave **≥ 10**. See
  [ADR-006](docs/decisions/ADR-006-pocket-id-oidc-deploy-order.md).
- **Per-app Pocket ID group + OIDC client:** dedicated group + client
  (`allowed_user_groups`); prefer TF Layer 3 (`terraform/pocketid-oidc.tf`).
  Name group, client id, and callbacks in the ADR. No shared/unrestricted
  clients without an ADR exception. See [docs/oidc-pocket-id.md](docs/oidc-pocket-id.md).
- **Always gate a dedicated Pocket ID group behind its app's enable flag.**
  `pocketid_oidc_enabled` alone must **not** create a group/client/Secret for
  an app that is not deployed. Gate `pocketid_group`, `pocketid_client`, the
  TF-seeded `kubernetes_secret_v1`, and the outputs on
  `var.pocketid_oidc_enabled && var.<app>_enabled` (add `<app>_enabled`, default
  `false`, if missing — [issue #109](https://github.com/vymarkov/k8s-homelab/issues/109)).
  Keep exactly one always-created **seed group** (created whenever
  `pocketid_oidc_enabled` is true) and anchor every consumer group's
  `depends_on` to it, so any subset of apps can be enabled without losing the
  first-auth 401-race serialization (ADR-006, `terraform/pocketid-oidc.tf`).
- **Coder:** Pocket ID UI login only; private clone = external auth (CE: one
  provider) — [ADR-009](docs/decisions/ADR-009-coder-github-external-auth.md).
  Bootstrap/seed exceptions and chart pin:
  [ADR-007](docs/decisions/ADR-007-coder-platform-k8s.md).
- Put auth quirks (HTTPS callbacks, catalog-vs-native OIDC gaps, connector
  setup) in the ADR Consequences — not only the PR.

