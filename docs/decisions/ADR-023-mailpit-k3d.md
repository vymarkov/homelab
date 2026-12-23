# ADR-023: Mailpit on k3d so Pocket ID can email login codes

- Status: Proposed
- Date: 2026-10-25
- Deciders: owner
- Related: ADR-006 (Pocket ID), ADR-013 (Homepage OIDC), ADR-019 (shared namespaces)

> **Note (ADR-055):** on Pocket ID v3 the `pocket-id-smtp` ConfigMap uses
> `EMAIL_LOGIN_CODES=enabled` (not `EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED`),
> adds `SMTP_ENABLED` and `EMAIL_LOGIN_CODES_FOR_ADMINS`, and the mail subject is
> `Your {appName} login code`. See [ADR-055](ADR-055-pocket-id-v3-upgrade.md).

## Context

Pocket ID (Argo app `platform-pocket-id`, image `ghcr.io/pocket-id/pocket-id:v2.15.0`)
is passkey-first. Email one-time codes exist (`EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED`)
but the chart values set no `SMTP_*` / `EMAIL_*` / `UI_CONFIG_DISABLED`. On the k3d
sandbox (`homelab-sandbox` / env `homelab-sandbox-101`) there is no real mail
server, so agents cannot complete Homepage (or other OIDC) login in a browser.

A mailbox that holds login codes is a login for anyone who can open the HTTP UI.
This must stay on k3d, ClusterIP only, never Ingress, never prod/Talos/DR.

`argocd/config/features.yaml` is global unless a profile overlay sets `enabled`
(ADR-026). Mailpit still is not a day-2 app for Argo: per-env gating is
Terraform, off-by-default `<x>_enabled` with `count`.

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
    extras). No variable and no resources in `terraform/`
    or `examples/disaster-recovery/`. Prod plan is unchanged.
2. **`mailpit_enabled`** (bool) in `examples/complete/variables.tf`. Default
   **true** (k3d example only). Mailpit is the SMTP catcher so Pocket ID OTP
   login emails can be read during UI checks. `just provision` uses that
   default (it only passes `-var=env=…`). Bare `terraform apply` in
   `examples/complete` also enables Mailpit. Pass
   `-var=mailpit_enabled=false` or `TF_VAR_mailpit_enabled=false` to skip it.
    Never add this variable to `terraform/`.
3. **Placement (ADR-019):** Deployment + Service in **`platform-system`**
   (other apps depend on it). Mailpit is **not an operator**: no CRDs, no
   finalizers, no Helm chart. Own ServiceAccount `mailpit`,
   `automountServiceAccountToken: false`. No Ingress, no PVC (Mailpit’s
   default temp DB). Service ClusterIP: SMTP **1025**, HTTP **8025**.
   `MP_MAX_MESSAGES=50`. Image
   `axllent/mailpit:v1.32.0@sha256:0790692be935ea4420d085694f7985b1f692ca6a8771ab0e0bd8ba75ac180498`
   (linux/amd64, pulled 2026-10-25). Namespace names come from
   `module.k8s.platform_system_namespace` and `module.k8s.pocket_id_namespace`
   (Terraform outputs of the real `kubernetes_namespace_v1` resources) so
   apply waits on those namespaces.
   **ADR-019 spec check 8** (`platform-system` after apply = only
   `serviceaccount/default` and `configmap/kube-root-ca.crt`) still holds on
   **prod** (`terraform/` never creates Mailpit). On **k3d** with Mailpit
   on, `platform-system` also has Mailpit’s SA, Deployment, and Service.
   That is a test-only SMTP catcher, not a new operator in the shared
   namespace. Check 8 on k3d should allow those three objects when
   `mailpit_enabled` is on. Moving Mailpit to its own namespace would be a
   different placement decision.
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

   No `SMTP_USER` / `SMTP_PASSWORD`. When `mailpit_enabled` is false the
   ConfigMap is not created. `envFrom` `optional: true` then injects
   **nothing**, so prod Pocket ID env (including `UI_CONFIG_DISABLED`) is
   unchanged. Merging the optional `envFrom` stanza is a one-time pod
   template change if prod Git did not have it yet; after that, a missing
   optional ConfigMap does not set SMTP and does not keep restarting Pocket
   ID. There is no “prod Pocket ID restarts / takes Mailpit SMTP after
   merge” path. **Caveat (k3d only, ConfigMap present):**
   `UI_CONFIG_DISABLED=true` means Application Configuration comes from env
   or Pocket ID defaults, not the DB UI. Restart the Pocket ID pod after
   the ConfigMap appears or changes (`envFrom` is read at start).
6. **Helper** `devbox run just mailpit-otp` (in `examples/complete/justfile`,
   imported at the repo root). Run `just` inside devbox so k3d is on PATH.
   `--purge` deletes all messages first. Poll only mails `To:<email>`,
   subject `Login Code`, Created at or after the poll started, with a
   `/lc/<code>` link. Print that code, then delete the matched search. Do
   not extract a 6-char token from older or unrelated mail. Do not log the
   recipe stdout.
7. **How to check UIs:** `docs/testing/ui-checks.md`.

Out of scope: Tailscale Ingress or certs for Mailpit; prod SMTP; creating
Pocket ID users; ADR-021 / Backstage Phase 2.

## Consequences

- k3d can receive Pocket ID OTP mail without a public mailbox.
- Anyone who can `kubectl port-forward` to Mailpit can read codes. Keep it
  ClusterIP, k3d-only, and delete messages after reading.
- Pocket ID on k3d ignores UI-saved Application Configuration while the
  ConfigMap is mounted. Prod never mounts it (no Mailpit in `terraform/`;
  `examples/complete` defaults Mailpit on for k3d only).
- Argo must sync `argocd/apps/pocket-id/values.yaml` from a Git revision that
  has the optional `envFrom` (throwaway branch when testing an unmerged ADR).

## Test plan

1. `terraform fmt -check` / `validate` in `terraform/` and `examples/complete/`.
2. Plan the prod root (`terraform/`): no Mailpit, no `pocket-id-smtp`.
3. Plan `examples/complete` with default (`mailpit_enabled=true`): add
   Deployment/Service/SA/ConfigMap only; no Tailscale operator rename, no
   Ingress/cert changes. Plan with `-var=mailpit_enabled=false`: no Mailpit
   resources. `terraform/` plan: no Mailpit, no `pocket-id-smtp`.
4. `devbox run just --dry-run mailpit-otp --purge` and shellcheck the rendered recipe.
   Fake a Pocket ID-style mail into a local Mailpit and extract both 6-char
   and 12-char codes.
5. On k3d `homelab-sandbox` / env `homelab-sandbox-101`: one
   `just provision homelab-sandbox-101` after a
   throwaway GitOps revision. Mailpit Ready; Pocket ID env **names** include
   the SMTP keys (`env | cut -d= -f1`); send mail.
6. Browser: Homepage MagicDNS → Pocket ID Email Login → code from
   `devbox run just mailpit-otp` in the same session → dashboard. See
   `docs/testing/ui-checks.md`.
