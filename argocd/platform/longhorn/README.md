# Longhorn (platform)

Helm values: `values.yaml`. Helm stays in Terraform (ADR-003); keep
`platform-longhorn` `enabled: "false"` in features.yaml.

PostgreSQL-related Longhorn `RecurringJob` lives under
`argocd/postgresql/recurringjob-postgresql-daily-backup.yaml` (synced by
`platform-cnpg-cluster`), not here.
