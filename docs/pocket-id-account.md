# Create a Pocket ID account

Terraform does not create this user. Pocket ID is passkey-only: there is no
password. The page must be HTTPS. WebAuthn does not run on plain HTTP.

Do this after the Argo CD app `platform-pocket-id` is Healthy, when a person
needs to sign in. Step 3 in
[examples/complete/README.md](../examples/complete/README.md) does not wait on
this. `pocketid_oidc_enabled` authenticates with `STATIC_API_KEY`, which
Pocket ID accepts before any human admin exists. `/setup` still works after
that key is set: the static key is a separate user named "Static API User".

## First admin

Open `APP_URL` from ConfigMap `pocket-id-public` (or Terraform output
`pocket_id_app_url`) plus `/setup`, once:

`https://pocket-id<suffix>.<tailnet>.ts.net/setup`

`suffix` is empty when `env` is `prod`, otherwise `-${env}`. Sandbox is
`https://pocket-id-sandbox.<tailnet>.ts.net/setup`. `<tailnet>` is
`tailnet_network_name`.

Register the admin with a passkey (platform authenticator or security key).
`/setup` works only while no admin exists. After that, sign in at the same
host with that passkey.

## Later users

Add them in the admin UI. Each person registers their own passkey from the
signup link. Coder users also need the Pocket ID group `coder-users`.
