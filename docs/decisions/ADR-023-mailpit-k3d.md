# ADR-023: Mailpit on k3d so Pocket ID can email login codes

- Status: Proposed
- Date: 2026-10-25
- Deciders: Vitaly Markov
- Related: ADR-006 (Pocket ID), ADR-013 (Homepage OIDC), ADR-019 (shared namespaces)

## Context

Pocket ID (Argo app `platform-pocket-id`, image `ghcr.io/pocket-id/pocket-id:v2.15.0`)
is passkey-first. Email one-time codes exist (`EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED`)
but the chart values set no `SMTP_*` / `EMAIL_*` / `UI_CONFIG_DISABLED`. On the k3d
sandbox (`homelab-sandbox` / env `homelab-sandbox-101`) there is no real mail
server, so agents cannot complete Homepage (or other OIDC) login in a browser.

A mailbox that holds login codes is a login for anyone who can open the HTTP UI.
This must stay on k3d, ClusterIP only, never Ingress, never prod/Talos/DR.

`argocd/config/features.yaml` is global (no per-env switch). Per-env gating is
Terraform: off-by-default `<x>_enabled` with `count`. Mailpit is not a day-2
app for Argo.

Pocket ID env names checked against **v2.15.0** source
(`backend/internal/common/env_config.go`, `backend/internal/appconfig/model.go`)
and the current docs page. They match: `UI_CONFIG_DISABLED`, `SMTP_HOST`,
`SMTP_PORT`, `SMTP_FROM`, `SMTP_TLS`, `SMTP_USER`, `SMTP_PASSWORD`,
`EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED`,
`EMAIL_LOGIN_NOTIFICATION_ENABLED`. No rename vs newer docs. Email subject is
`Login Code`. Unauthenticated codes are 6 unambiguous characters (TTL ≤ 15 min);
admin codes with a longer TTL are 12.

## Options

1. **Mailpit** (`axllent/mailpit`, pin `v1.32.0` by digest). Small, REST API
   (`/api/v1/search`, delete), SMTP + HTTP, Apache-2.0, still maintained.
   **Chosen.**
2. **MailHog.** Same idea, but upstream is unmaintained. **Rejected.**
3. **Inbucket.** Heavier (web + REST + SMTP + POP). More than we need.
   **Rejected.**
4. **smtp4dev.** Windows-first; Linux images exist but the API is not as
   small as Mailpit’s. **Rejected.**
5. **MailCatcher.** Ruby, less convenient REST. **Rejected.**
6. **Pocket ID admin UI / API SMTP settings only** (`UI_CONFIG_DISABLED` off,
   click through Application Configuration). Not in Git, lost on reinstall,
   easy to point prod at the same host by mistake. **Rejected** as the
   source of truth (UI remains a break-glass check).
7. **Argo `features.yaml` toggle.** Would ship Mailpit (or SMTP env) to every
   cluster that syncs the same Git. **Rejected.** Gating is Terraform on the
   k3d root only.

## Decision

1. **Mailpit lives only in `examples/complete/`** (same idea as other k3d-only
   extras). No variable and no resources in `terraform/` or `terraform-talos/`
   or `terraform-dr/`. Prod plan is unchanged.
2. **`mailpit_enabled`** (bool) in `examples/complete/variables.tf`. Default
   **true** on that root: the example is k3d-only, ClusterIP, and UI OTP checks
   are the reason it exists. Override with
   `TF_VAR_mailpit_enabled=false` if a sandbox must not get a mailbox.
   `just provision` overwrites `TF_CLI_ARGS` to `-var=env=…` only, so extra
   flags go through `TF_VAR_*`.
3. **Placement (ADR-019):** Deployment + Service in **`platform-system`**
   (other apps depend on it). Own ServiceAccount `mailpit`,
   `automountServiceAccountToken: false`. No Ingress, no PVC (Mailpit’s
   default temp DB). Service ClusterIP: SMTP **1025**, HTTP **8025**.
   `MP_MAX_MESSAGES=50`. Image
   `axllent/mailpit:v1.32.0@sha256:0790692be935ea4420d085694f7985b1f692ca6a8771ab0e0bd8ba75ac180498`
   (linux/amd64, pulled 2026-10-25).
4. **NetworkPolicy** only when `mailpit_enabled && network_policies_enabled`:
   allow TCP 1025 from namespace `pocket-id`. The shared default-deny stays
   behind the existing flag in `terraform/network-policies.tf` (still off).
5. **Pocket ID wiring without changing prod:** in
   `argocd/apps/pocket-id/values.yaml` add optional `envFrom` ConfigMap
   `pocket-id-smtp` (`optional: true`). Terraform in `examples/complete/`
   creates that ConfigMap in namespace `pocket-id` only when Mailpit is on:

   | Key | Value |
   | --- | --- |
   | `UI_CONFIG_DISABLED` | `true` |
   | `SMTP_HOST` | `mailpit.platform-system.svc.cluster.local` |
   | `SMTP_PORT` | `1025` |
   | `SMTP_FROM` | `noreply@mailpit.local` (v2.15.0 rejects `Name <email>` display form) |
   | `SMTP_TLS` | `none` |
   | `EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED` | `true` |
   | `EMAIL_LOGIN_NOTIFICATION_ENABLED` | `false` |

   No `SMTP_USER` / `SMTP_PASSWORD`. Prod has no ConfigMap; the optional ref
   is a no-op. **Caveat:** `UI_CONFIG_DISABLED=true` means every Application
   Configuration setting comes from env or Pocket ID defaults, not the DB UI.
   On k3d that turns on unauthenticated email login and SMTP as above; other
   UI knobs (app name, session duration, signup policy, WebAuthn, LDAP, …)
   revert to v2.15.0 defaults for that pod. Restart the Pocket ID pod after
   the ConfigMap appears or changes (`envFrom` is read at start).
6. **Helper** `scripts/mailpit-otp.sh`: poll Mailpit for `to:<email>` and
   subject `Login Code`, print only the code, delete the matched messages.
   `--purge` deletes all messages first.
7. **How to check UIs:** `docs/testing/ui-checks.md`.

Out of scope: Tailscale Ingress or certs for Mailpit; prod SMTP; creating
Pocket ID users; ADR-021 / Backstage Phase 2.

## Consequences

- k3d can receive Pocket ID OTP mail without a public mailbox.
- Anyone who can `kubectl port-forward` to Mailpit can read codes. Keep it
  ClusterIP, k3d-only, and delete messages after reading.
- Pocket ID on k3d ignores UI-saved Application Configuration while the
  ConfigMap is mounted.
- Argo must sync `argocd/apps/pocket-id/values.yaml` from a Git revision that
  has the optional `envFrom` (throwaway branch when testing an unmerged ADR).

## Test plan

1. `terraform fmt -check` / `validate` in `terraform/` and `examples/complete/`.
2. Plan the prod root (`terraform/`): no Mailpit, no `pocket-id-smtp`.
3. Plan `examples/complete` with `mailpit_enabled=true` (and with the
   default): add Deployment/Service/SA/ConfigMap only; no Tailscale operator
   rename, no Ingress/cert changes.
4. `shellcheck scripts/mailpit-otp.sh`. Fake a Pocket ID-style mail into a
   local Mailpit and extract both 6-char and 12-char codes.
5. On k3d `homelab-sandbox` / env `homelab-sandbox-101`: one
   `TF_VAR_mailpit_enabled=true just provision homelab-sandbox-101` after a
   throwaway GitOps revision. Mailpit Ready; Pocket ID env **names** include
   the SMTP keys (`env | cut -d= -f1`); send mail.
6. Browser: Homepage MagicDNS → Pocket ID Email Login → code from the script
   in the same session → dashboard. See `docs/testing/ui-checks.md`.
