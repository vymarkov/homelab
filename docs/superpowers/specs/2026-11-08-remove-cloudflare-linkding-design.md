# Design: Remove Cloudflare and Linkding

**Date:** 2026-11-08  
**Status:** Approved for planning  
**Approach:** One-shot deletion (no replacement public edge)

## Goal

Remove Cloudflare and Linkding from this repository’s Terraform, Argo CD, wrappers, secrets, and live guidance docs. The platform stays Tailscale-only for app access. Do not replace Linkding or Cloudflare Tunnel with another public ingress.

## Decisions (locked)

| Decision | Choice |
| --- | --- |
| Outcome | Drop Cloudflare **and** Linkding entirely |
| Depth | Full Git delete: TF, Argo, secrets, live docs/ADR inventory |
| Live cleanup | Assume never applied / already gone — **no destroy runbook** |
| Delivery | Single one-shot change (not phased; no new ADR) |

## Current state (context)

Cloudflare exists only to publish Linkding:

- Provider `cloudflare/cloudflare` + vars `cloudflare_api_token` / `cloudflare_account_id` / `cloudflare_zone_id` / `linkding_hostname`
- `terraform/cloudflare-tunnel.tf` — tunnel, tunnel config, DNS CNAME, `tunnel_token` output
- `terraform/linkding.tf` — Linkding Helm release + `cloudflared` Deployment (token from tunnel)
- Gated by `linkding_enabled` (default `false`)
- Argo `app-linkding` in `argocd/config/features.yaml` is already `enabled: "false"`
- `examples/complete` passes a dummy Cloudflare token and placeholder account/zone IDs
- `examples/disaster-recovery` still exposes Cloudflare/Linkding variables

No other day-2 app depends on the Cloudflare provider.

## Scope — delete

### Terraform

- Delete `terraform/cloudflare-tunnel.tf` and `terraform/linkding.tf`
- Remove Cloudflare from `terraform/providers.tf` (`required_providers` + `provider "cloudflare"`)
- Remove from `terraform/variables.tf`: `cloudflare_api_token`, `cloudflare_account_id`, `cloudflare_zone_id`, `linkding_enabled`, `linkding_hostname`
- Remove the Cloudflare tunnel comment in `terraform/main.tf`
- Keep `hashicorp/random` (used by Argo CD, PostgreSQL, Garage, etc.)

### Examples wrappers

- `examples/complete/main.tf` — drop Cloudflare/Linkding module inputs
- `examples/complete/secrets.enc.yaml` — remove the `cloudflare` key; re-encrypt with the existing age key
- `examples/complete/README.md` — drop Linkding from day-2 lists and the `cloudflare.api_token` secrets table row
- `examples/disaster-recovery/main.tf` + `variables.tf` — drop Cloudflare/Linkding passthrough vars and module inputs

### Argo CD

- Remove `app-linkding` from `argocd/config/features.yaml`
- Delete `argocd/apps/linkding/` and `argocd/apps/stubs/linkding/`
- Confirm no profile overlay (`features.*.yaml`) still references Linkding; remove if present

### Docs / ADR policy

**Update** (live guidance must not still prescribe Cloudflare/Linkding):

- `examples/complete/README.md` (above)
- `docs/best-practices/terraform-k8s.md` — replace Linkding enable/disable examples with a generic `<app>` placeholder (do not retarget to another real app)
- ADR-002 / ADR-003 — remove Cloudflare Tunnel + Linkding from current platform / ownership inventories and diagrams; keep Decision history; do not rewrite the whole ADR
- ADR-006 / ADR-013 / ADR-019 / ADR-026 / ADR-028 — only where they still imply Linkding or Cloudflare is in play; one-line inventory fix, not a rewrite

**Leave alone:**

- Finished `docs/superpowers/plans/*` and historical design specs
- ADR-001 TrueNAS “out of scope: Cloudflare” (still a valid exclusion)
- No new ADR for this removal

## Out of scope

- Replacing Linkding with another bookmark manager
- Tailscale Funnel / other public edge
- Destroying live Cloudflare tunnels, DNS, or a `linkding` namespace (assumed absent)
- Removing historical mentions in finished plans/specs
- Changing other cloud providers (AWS/S3-compatible, Tailscale, Pocket ID, etc.)

## Implementation shape (for the plan)

Preferred order inside one PR:

1. Delete Argo Linkding entry + paths (no TF dependency)
2. Delete TF Linkding/Cloudflare resources and provider/vars
3. Update examples wrappers + re-encrypt `secrets.enc.yaml`
4. Patch live docs / ADR inventories
5. Verify (below)

No state `terraform destroy` sequence. If a future apply ever finds orphaned state addresses, `terraform state rm` is an ops exception outside this design.

## Verification / success criteria

1. No Cloudflare provider, resources, or vars under `terraform/` or `examples/*`
2. No Linkding Helm/`cloudflared` TF; no Argo `app-linkding` / stubs / values
3. Targeted search on live paths (`terraform/`, `examples/`, `argocd/`, `docs/best-practices/`, ADRs listed above, `examples/complete/README.md`) shows no remaining prescriptions of Cloudflare/Linkding except intentional historical leftovers agreed above
4. `terraform -chdir=examples/complete init` succeeds without the Cloudflare provider; `plan` does not require Cloudflare/Linkding inputs
5. No destroy runbook shipped

## Risks

| Risk | Mitigation |
| --- | --- |
| Encrypted tfvars / local `.env` still hold unused Cloudflare keys | Safe leftover; optional human cleanup; not required for plan success |
| ADR examples still name Linkding after a shallow edit | Checklist in verification search |
| Profile overlays reintroduce `app-linkding` | Grep `features*.yaml` in the PR |

## Non-goals for follow-up

Do not reintroduce a Cloudflare provider “just in case.” Any future public app needs its own ADR and must not silently revive this tunnel pattern without an explicit decision.
