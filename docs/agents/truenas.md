# Agent notes: TrueNAS (midclt)

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## TrueNAS (`midclt`)

The DevContainer installs the official TrueNAS websocket client (`midclt`) via
the `truenas-cli` feature (`ghcr.io/vymarkov/devcontainer-features/truenas-cli`).
Credentials live in `.env` (gitignored):

- `TRUENAS_API_URL` — websocket URI (`wss://<host>/api/current`)
- `TRUENAS_USERNAME` — user the API key belongs to (required by the TS-26 client)
- `TRUENAS_API_KEY` — raw key (`{id}-{secret}`) or path to a key file

Authenticated calls need `-U` / `-K` / `--plain` / `--insecure`. Recipes and
stuck-app diagnosis: [docs/truenas-troubleshooting.md](docs/truenas-troubleshooting.md).

### Gotchas (from lab use)

- Prefer **`wss://…/api/current`**. On TrueNAS 25.04+, API keys used over
  insecure `ws://` can be **auto-revoked**; reset the key in the UI after that.
- `midclt` does **not** read the API key from an env var by itself — pass `-K`
  (and `-U`). Exporting `TRUENAS_API_*` only helps shell expansion.
- TS-26 `midclt` defaults to SCRAM; TrueNAS before 26 needs **`--plain`**.
- Self-signed NAS certs need **`--insecure`** (or install the CA in the trust store).
- `ping` can succeed without auth; treat `call …` login errors as the real check.
- Do not set a dataset `quota`/`refquota` below current used space.

### TrueNAS catalog apps vs. native app configuration

When evaluating or implementing a TrueNAS SCALE community/catalog app
(via Terraform `truenas_app` values, `midclt`, or the UI), agents MUST
compare two distinct surfaces before assuming a feature is available:

- what can be configured through the TrueNAS app **`values` / `questions.yaml`
  / catalog schema** (i.e. what the chart author exposed as app config), versus
- what the **application itself** supports for configuration independent of
  the deployment platform (official upstream docs, environment variables,
  config file, admin UI).

The catalog schema is frequently a strict subset of what the upstream app
supports — do not assume TrueNAS `values` cover a feature just because the
app documents it upstream. Concretely:

1. Read the catalog app's `questions.yaml` / rendered `values` schema (via
   `midclt call catalog.get_item_details` or the app's edit form in the UI)
   *before* claiming a setting is or isn't configurable through TrueNAS.
2. Read the upstream app's own docs/config reference to see the full set of
   options it supports, independent of any packaging.
3. If a feature exists upstream but has no corresponding catalog `values`
   field, **document the gap explicitly** (in the PR description, ADR, or a
   code comment) rather than silently assuming TrueNAS handles it. State the
   gap in terms of: what's missing, what native workaround exists (env var
   injection, mounting a custom config file, using an admin API/UI), and any
   consequence (e.g. hand-editing a config file usually locks the
   corresponding section out of the app's own admin UI going forward).
4. Prefer the native/upstream configuration path (or a deliberate, documented
   workaround) over inventing a TrueNAS-values-only solution that doesn't
   actually exist in the catalog schema.

See `docs/decisions/ADR-001-truenas-immich-terraform.md` for a worked example
of validating `values` against `questions.yaml` before implementation.

