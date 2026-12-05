# Agent notes: PostgreSQL backups (always check)

Moved from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

Before calling postgres backup work done, verify these paths exist in Git and
are covered by ApplicationSet (`platform-cnpg-cluster` → `argocd/postgresql/`):

| Kind | Path | Notes |
|------|------|--------|
| CNPG `ScheduledBackup` | `argocd/postgresql/scheduled-backup.yaml` | Logical backup (~3 AM); needs TF `postgresql_backup_enabled` + S3 secret |
| CNPG `Backup` (optional/manual) | `argocd/postgresql/backup.yaml` | On-demand style CR |
