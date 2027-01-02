## [0.14.0](https://github.com/vymarkov/homelab/compare/v0.13.0...v0.14.0) (2027-01-02)

### Features

* **policy:** enforce Pod resources for Pocket ID and PostgreSQL (ADR-060) ([d93c891](https://github.com/vymarkov/homelab/commit/d93c89122ed6922920d9a73d40c52ccad61975a8))

## [0.13.0](https://github.com/vymarkov/homelab/compare/v0.12.0...v0.13.0) (2027-01-02)

### Features

* **cnpg:** own the cnpg-system namespace in Git (ADR-060) ([54d3866](https://github.com/vymarkov/homelab/commit/54d3866a6f7f0d7578522152c89ea05f094cc521))
* **platform:** set resources for Argo CD, ESO, SOPS, CNPG and the ARC listener ([730422a](https://github.com/vymarkov/homelab/commit/730422a3b305d5e064b4bc3f5b321171986b34b7))
* **policy:** add the Pod resource admission policy (ADR-060) ([73f0490](https://github.com/vymarkov/homelab/commit/73f04908e8be3af1b2e000863ba3e0420b88af05))
* **policy:** enforce Pod resources in the phase 1 namespaces (ADR-060) ([d1f3cab](https://github.com/vymarkov/homelab/commit/d1f3cab375caf0f1254fd7a036946ce0c10a6d63))
* **policy:** render Forgejo and Coder bindings from their own values ([f78818b](https://github.com/vymarkov/homelab/commit/f78818b5ec4773f885f4d212151dda9d31b3e1ad))
* **policy:** scope pod resource admission to individual services ([3cb62d4](https://github.com/vymarkov/homelab/commit/3cb62d45941605ab8bd8de638c7f3444e1e0afb7))
* **policy:** wrap upstream charts so their apps own ADR-060 bindings ([9c9bcc9](https://github.com/vymarkov/homelab/commit/9c9bcc9d0fe20572668996c43094d0bc36e10d66))

### Bug Fixes

* **argocd:** size ADR-060 resources above prod peaks ([2c29982](https://github.com/vymarkov/homelab/commit/2c29982c2d19ca932504fec270360a77a17943ad))
* **ci:** render the ARC scale-set wrapper with CI values in helm-charts ([2b36472](https://github.com/vymarkov/homelab/commit/2b36472d2d37473d945c47cb3f23acca3ebecdf8))

## [0.12.0](https://github.com/vymarkov/homelab/compare/v0.11.0...v0.12.0) (2026-12-30)

### Features

* **playwright-mcp:** add browser MCP behind LiteLLM on k3d (ADR-058) ([c091978](https://github.com/vymarkov/homelab/commit/c0919789174e961f224b25961c4ce456efda8051))
* **terraform:** allow LiteLLM to reach Playwright MCP under NetworkPolicy ([7f7ee11](https://github.com/vymarkov/homelab/commit/7f7ee112eaa89240d772a5b08c05ed42b40e62ac))

### Bug Fixes

* **playwright-mcp:** let the k3d check pass when LiteLLM and the browser are both off ([7b0141d](https://github.com/vymarkov/homelab/commit/7b0141df44880b7a6b1ccbdf004f1aa83ef0dce9))

## [0.11.0](https://github.com/vymarkov/homelab/compare/v0.10.0...v0.11.0) (2026-12-26)

### Features

* **argocd:** add app-plex, off the LAN until claimed (ADR-057) ([8ec2f27](https://github.com/vymarkov/homelab/commit/8ec2f27f4377ca0d9ad6e00775627e2b145ac4b4))
* **terraform:** add the plex namespace and Tailscale Ingress (ADR-057) ([6ecaabc](https://github.com/vymarkov/homelab/commit/6ecaabc7aed2ff8243dffa6290ff760347483961))

### Bug Fixes

* **plex:** fail liveness on an unclaimed server and guard every start (ADR-057) ([eafd170](https://github.com/vymarkov/homelab/commit/eafd1705fedd6bd1f6355313ec31090051021bdf))
* **plex:** restart only when the claim is lost, not when plex.tv is unreachable (ADR-057) ([cc3f88e](https://github.com/vymarkov/homelab/commit/cc3f88e8675bc63c153e0f97efa698064f05ad86))

## [0.10.0](https://github.com/vymarkov/homelab/compare/v0.9.1...v0.10.0) (2026-12-25)

### Features

* **argocd:** add app-jellyfin with Pocket ID SSO (ADR-056) ([08a19a3](https://github.com/vymarkov/homelab/commit/08a19a35028f6a8bb2a12db1d5b08f85c61f838a))
* **jellyfin:** key SSO links by Pocket ID sub (ADR-056 Q1=A) ([e391b6c](https://github.com/vymarkov/homelab/commit/e391b6c50483fd165d4c8bfdf243264d9e444148))
* **terraform:** add the jellyfin namespace and Tailscale Ingress (ADR-056) ([dc9ea1e](https://github.com/vymarkov/homelab/commit/dc9ea1e8d91c0e0673a176ce25472e8cf74659b9))

## [0.9.1](https://github.com/vymarkov/homelab/compare/v0.9.0...v0.9.1) (2026-12-24)

### Bug Fixes

* **homepage:** scope Vaultwarden pod-selector to the main controller ([e45cb08](https://github.com/vymarkov/homelab/commit/e45cb084f03eb8e0820267300f7a41667785884a))

## [0.9.0](https://github.com/vymarkov/homelab/compare/v0.8.0...v0.9.0) (2026-12-24)

### Features

* **litellm:** add Cloudflare API MCP upstream ([e6059ac](https://github.com/vymarkov/homelab/commit/e6059ace1e39156cb255ebaa0ee5d5e18b3cedb5))

## [0.8.0](https://github.com/vymarkov/homelab/compare/v0.7.0...v0.8.0) (2026-12-24)

### ⚠ BREAKING CHANGES

* **terraform:** module input pocketid_oidc_enabled is removed; delete it
from the root module before applying this version.
* **terraform:** input pocketid_base_url_override and the pocketid_*
outputs are removed; run docs/rollouts/ADR-037-pocket-id-operator.md
before the first apply.

### Features

* **argocd:** add pocket-id-operator and pocket-id-clients rows (ADR-037) ([bf559cb](https://github.com/vymarkov/homelab/commit/bf559cbcfd9bed56c2f646ade68c8bc52f691a33))
* **onetimesecret:** move the oauth2-proxy cookie secret to its own Secret (ADR-037) ([8434436](https://github.com/vymarkov/homelab/commit/8434436c18d811453ad20551e6608ce95474bcb0))
* **pocket-id-clients:** add local chart for operator OIDC clients and groups (ADR-037) ([17df06b](https://github.com/vymarkov/homelab/commit/17df06b0c3327ab085a1f1f5363275d0daa8eb8b))
* **pocket-id:** move each app's OIDC client and group CRs into its own values (ADR-037) ([703b599](https://github.com/vymarkov/homelab/commit/703b5997e58fedfef42f1636fa7020ad61fb624b))
* **renovate:** add homelab Renovate config for ADR-054 ([65337a8](https://github.com/vymarkov/homelab/commit/65337a83bcd5e386c1ae8e6443eea373980001d8))
* **renovate:** apply owner answers to ADR-054 and config ([c874412](https://github.com/vymarkov/homelab/commit/c8744121858a7fc9decaa0f560c37c2d01e54582))
* **terraform:** remove pocketid_oidc_enabled, Pocket ID OIDC is always on (ADR-037) ([48a51fa](https://github.com/vymarkov/homelab/commit/48a51fae79681f42839fadc788836b3d1b6de578))
* **terraform:** replace Pocket ID Layer 3 with operator-managed clients (ADR-037) ([db33462](https://github.com/vymarkov/homelab/commit/db334628556dcadbd6bf5cfe2ad3c74d3b8ffa8f))

### Bug Fixes

* **ci:** align setup-cluster skill guard and homepage check with operator-managed OIDC (ADR-037) ([188234b](https://github.com/vymarkov/homelab/commit/188234bbda3c0e9f204c9921dcb5a7bce896b72d))
* **renovate:** apply ADR-054 review findings ([7d00ce4](https://github.com/vymarkov/homelab/commit/7d00ce44ea2d1e55491076e3ca7e529f48f41335))
* **terraform:** keep a placeholder pocketid provider so removed blocks can forget (ADR-037) ([71e2ccf](https://github.com/vymarkov/homelab/commit/71e2ccfc96e0dbfb14f1a93d29d60a6cf1a0ce6b))

## [0.7.0](https://github.com/vymarkov/homelab/compare/v0.6.0...v0.7.0) (2026-12-23)

### Features

* **pocket-id:** upgrade Pocket ID to v3.3.0 and switch to the official provider ([e9264c6](https://github.com/vymarkov/homelab/commit/e9264c6ce49338b5f52c4ccd604729084cb3cf30))

### Bug Fixes

* **postgresql:** point the on-demand Backup at cluster postgresql ([eeba01e](https://github.com/vymarkov/homelab/commit/eeba01e2f0a4ec3b6dbc6db1683227850a3f588c))

## [0.6.0](https://github.com/vymarkov/homelab/compare/v0.5.1...v0.6.0) (2026-12-22)

### Features

* **agents:** rewrite the tailnet prune script in Go with tests ([c50e228](https://github.com/vymarkov/homelab/commit/c50e22863c50a85339ccfeff98286b813c0ea79c))
* **litellm:** add chart values, MCP sidecars and render checks (ADR-047) ([32c437a](https://github.com/vymarkov/homelab/commit/32c437a2e1ce8afd3ca3944a1d478b45c6696f14))
* **litellm:** add encrypted sandbox SopsSecrets for LiteLLM (ADR-047) ([4f19c61](https://github.com/vymarkov/homelab/commit/4f19c614b3781dac694900c27a46a94f684dd94a))
* **litellm:** add LiteLLM Argo rows, CNPG database and secret templates (ADR-047) ([64d6216](https://github.com/vymarkov/homelab/commit/64d6216883fe235d44635ce82c7ccb8b32f16476))
* **litellm:** add Terraform ConfigMap, Ingress, Pocket ID client and policy (ADR-047) ([e6e0a75](https://github.com/vymarkov/homelab/commit/e6e0a7591d16bee6fe9ee71b760b382c50d89b84))
* **litellm:** enable LiteLLM in examples/complete and document it (ADR-047) ([f3f2a7c](https://github.com/vymarkov/homelab/commit/f3f2a7c67380625f884ad5de77e6ec1cb61cdc3e))

## [0.5.1](https://github.com/vymarkov/homelab/compare/v0.5.0...v0.5.1) (2026-12-21)

### Bug Fixes

* **hermes:** leave the roster off to match Terraform on master ([bfb47f2](https://github.com/vymarkov/homelab/commit/bfb47f203d7d276abaa809397fac9e624cda22d7))
* **t3-relay:** pin the image published from this repo, not the k8s-homelab package ([5081d71](https://github.com/vymarkov/homelab/commit/5081d71faab60a387488cd02af29f07cd35ec509))

## [0.5.0](https://github.com/vymarkov/homelab/compare/v0.4.0...v0.5.0) (2026-12-21)

### Features

* **adr-052:** make ESO paths steady state ([#22](https://github.com/vymarkov/homelab/issues/22)) ([904dda9](https://github.com/vymarkov/homelab/commit/904dda9db02dced92124c0fca0c73b71d2348ca1))

## [0.4.0](https://github.com/vymarkov/homelab/compare/v0.3.0...v0.4.0) (2026-12-20)

### Features

* **writing-an-adr:** require two-provider review and cross-critique ([#18](https://github.com/vymarkov/homelab/issues/18)) ([87f72ac](https://github.com/vymarkov/homelab/commit/87f72acd8d0b2b8e9675858be0505be5485837c0))

## [0.3.0](https://github.com/vymarkov/homelab/compare/v0.2.0...v0.3.0) (2026-12-20)

### Features

* **hermes:** point Hermes at the LiteLLM MCP gateway ([#17](https://github.com/vymarkov/homelab/issues/17)) ([e341285](https://github.com/vymarkov/homelab/commit/e341285474af3c50579b27b8af3282e06b456ff1))

## [0.2.0](https://github.com/vymarkov/homelab/compare/v0.1.0...v0.2.0) (2026-12-20)

### Features

* **hermes:** add Vaultwarden source artifact image (ADR-053 PR 1) ([#19](https://github.com/vymarkov/homelab/issues/19)) ([2c7aa69](https://github.com/vymarkov/homelab/commit/2c7aa699293a6c118af1649e67afdb0c7864d034))

## [0.16.1](https://github.com/vymarkov/k8s-homelab/compare/v0.16.0...v0.16.1) (2026-12-10)

### Bug Fixes

* **just:** fall back to the machine hostname when HOSTNAME is not exported ([#119](https://github.com/vymarkov/k8s-homelab/issues/119)) ([cd7c44f](https://github.com/vymarkov/k8s-homelab/commit/cd7c44f533ef8ef865458df469c1699f9331edfb))

## [0.16.0](https://github.com/vymarkov/k8s-homelab/compare/v0.15.0...v0.16.0) (2026-12-10)

### Features

* **homepage:** opt-in MCP kustomize component (ADR-050) ([f02c6a5](https://github.com/vymarkov/k8s-homelab/commit/f02c6a571735daaa16c3fa3a35204444134a7df8))

### Bug Fixes

* **scripts:** add initContainers to Reloader coverage and use diff -u (2026-12-10 code-review) ([cb2692a](https://github.com/vymarkov/k8s-homelab/commit/cb2692a3a21f59f463fc9c69f32dc95f75be9391))

## [0.15.0](https://github.com/vymarkov/k8s-homelab/compare/v0.14.0...v0.15.0) (2026-12-09)

### Features

* **devcontainer:** pin Devbox 0.23.0 via local devcontainer feature ([be888e3](https://github.com/vymarkov/k8s-homelab/commit/be888e33874beadbbbab1d163afd0786669340d4))
* **devcontainer:** use the published devbox feature ([fea2fc0](https://github.com/vymarkov/k8s-homelab/commit/fea2fc050571c5a27362b8ea7ae990a0c7f1db17))

## [0.14.0](https://github.com/vymarkov/k8s-homelab/compare/v0.13.0...v0.14.0) (2026-12-08)

### Features

* **forgejo:** back up the database with pg_dump and add a restore Job ([3114485](https://github.com/vymarkov/k8s-homelab/commit/311448539cdb4ac8ef982a0105997b5473d39b12))
* **forgejo:** chart values, URI bridge, k3d overlay and Reloader ([350d880](https://github.com/vymarkov/k8s-homelab/commit/350d880cac39e9bd017246663ff2e850be9bcfff))
* **forgejo:** CNPG database, role and SopsSecrets ([5ca1209](https://github.com/vymarkov/k8s-homelab/commit/5ca1209c7964730b672accafc0c4b33447248e9c))
* **forgejo:** configurable external S3 for clusters without Garage ([819f11e](https://github.com/vymarkov/k8s-homelab/commit/819f11ea16724300cc2295d7449cdd6bafe956bf))
* **forgejo:** dump backup CronJob to the Garage backup bucket ([54b2623](https://github.com/vymarkov/k8s-homelab/commit/54b26236f294df83672d93be60f275a8c3febca7))
* **forgejo:** keep the backup CronJob off on k3d ([328fbd1](https://github.com/vymarkov/k8s-homelab/commit/328fbd1da844d04e8c3bd14f603b03075be90438))
* **forgejo:** terraform host, OIDC client, S3 secrets and buckets ([357f926](https://github.com/vymarkov/k8s-homelab/commit/357f92626ddcffc58311fb7ae6efa175d233c6de))

### Bug Fixes

* **check-features-overlays:** add platform-sops-secrets-operator to k3d allowed extras ([9f38ce1](https://github.com/vymarkov/k8s-homelab/commit/9f38ce114f51492e09f775fec8695ac17576fb28))
* **forgejo:** fail the plan without S3 and validate the Forgejo variables ([6ce548d](https://github.com/vymarkov/k8s-homelab/commit/6ce548d3738a7bd9f93ee7fe6e805fbec143cf02))
* **forgejo:** update terraform tests for S3 config split ([87b247f](https://github.com/vymarkov/k8s-homelab/commit/87b247fa8518c4f2871de7190c99e66f9328a911))
* **k3d:** add autoSync to sops-secrets-operator overlay ([ea00ae1](https://github.com/vymarkov/k8s-homelab/commit/ea00ae17cee347d38cd8e7904dd58b1789602ec2))
* **k3d:** enable sops-secrets-operator for forgejo testing ([e7ccb7c](https://github.com/vymarkov/k8s-homelab/commit/e7ccb7c770fcd1d116d1f6131e9d1d32d3828247))
* **k3d:** use only allowed overlay keys for sops-secrets-operator ([298083b](https://github.com/vymarkov/k8s-homelab/commit/298083b09ba9aba49005e580b0079258b38a3a34))

## [0.13.0](https://github.com/vymarkov/k8s-homelab/compare/v0.12.1...v0.13.0) (2026-12-06)

### Features

* **vaultwarden:** add encrypted role and DATABASE_URL SopsSecrets ([95fd4c5](https://github.com/vymarkov/k8s-homelab/commit/95fd4c5e1e08dbf48a7a45457e063ec6498d7c88))
* **vaultwarden:** app-template values, k3d overlay and Reloader ([e3fd479](https://github.com/vymarkov/k8s-homelab/commit/e3fd479cff93b0db6fbd701e8e0c1a6f886e6c1a)), closes [#71](https://github.com/vymarkov/k8s-homelab/issues/71)
* **vaultwarden:** CNPG role, database and SopsSecret templates ([c6b01c2](https://github.com/vymarkov/k8s-homelab/commit/c6b01c23309cb8084c743c478c3122265842ddaa)), closes [#71](https://github.com/vymarkov/k8s-homelab/issues/71)
* **vaultwarden:** nightly /data backup, restore runbook and manifests ([b79b913](https://github.com/vymarkov/k8s-homelab/commit/b79b9130d3fd9b412f83ab6c0092a65e462a08c1)), closes [#71](https://github.com/vymarkov/k8s-homelab/issues/71)
* **vaultwarden:** terraform namespace, ingress, DOMAIN configmap, OIDC client ([a1a417b](https://github.com/vymarkov/k8s-homelab/commit/a1a417b97d956088ef2f7f3a1fab78cfa1fba581))

### Bug Fixes

* **vaultwarden:** keep the Deployment name with two controllers ([7ec8bb5](https://github.com/vymarkov/k8s-homelab/commit/7ec8bb58541827983bde0500ec3b11f947a3d7bd))
* **vaultwarden:** read the optional admin token through envFrom ([50fa5f7](https://github.com/vymarkov/k8s-homelab/commit/50fa5f7705239b1eb9f7708c82176268babf42ec))

## [0.12.1](https://github.com/vymarkov/k8s-homelab/compare/v0.12.0...v0.12.1) (2026-12-05)

### Bug Fixes

* **ci:** normalise secretsPath on both sides of the features overlay check ([1e2f304](https://github.com/vymarkov/k8s-homelab/commit/1e2f304b258f326317077666b34e8f103f593a8a)), closes [#134](https://github.com/vymarkov/k8s-homelab/issues/134)

## [0.12.0](https://github.com/vymarkov/k8s-homelab/compare/v0.11.0...v0.12.0) (2026-12-05)

### Features

* **argocd:** create namespaces before Reloader, wire it for atuin, coder, pocket-id ([#119](https://github.com/vymarkov/k8s-homelab/issues/119)) ([1cbe32f](https://github.com/vymarkov/k8s-homelab/commit/1cbe32f3ce061c9326ee88ed67b09de04d017ad0))
* **argocd:** sync app secrets inside the app Application via secretsPath ([#119](https://github.com/vymarkov/k8s-homelab/issues/119)) ([a5d1304](https://github.com/vymarkov/k8s-homelab/commit/a5d13043bde75509e4234afb5e5a513f69783558))
* **backstage:** connect to Postgres through POSTGRES_URL ([#119](https://github.com/vymarkov/k8s-homelab/issues/119)) ([a69d2c9](https://github.com/vymarkov/k8s-homelab/commit/a69d2c9d1bb444043de9b45ac8738b96d68d3451))
* **secrets:** add just secrets-init ([#119](https://github.com/vymarkov/k8s-homelab/issues/119)) ([859b17d](https://github.com/vymarkov/k8s-homelab/commit/859b17da84ba21fcb6ce6eac8c4902b2f89b6750))
* **secrets:** add yaml.example templates for all SopsSecrets ([#119](https://github.com/vymarkov/k8s-homelab/issues/119)) ([d140a15](https://github.com/vymarkov/k8s-homelab/commit/d140a15a603c4f65758148159dc0cfc6eaa3b2cc))

## [0.11.0](https://github.com/vymarkov/k8s-homelab/compare/v0.10.0...v0.11.0) (2026-12-05)

### Features

* **devcontainer:** add mise via community feature ([88415e1](https://github.com/vymarkov/k8s-homelab/commit/88415e163ebfe5657a1e1322bb52daf00715cacc))

## [0.10.0](https://github.com/vymarkov/k8s-homelab/compare/v0.9.0...v0.10.0) (2026-12-05)

### Features

* **devcontainer:** add Claude Code, OpenCode and Codex CLI features ([c250d22](https://github.com/vymarkov/k8s-homelab/commit/c250d2206af443df64e38e4b07f4bb8d0b5d8c27))

## [0.9.0](https://github.com/vymarkov/k8s-homelab/compare/v0.8.0...v0.9.0) (2026-12-03)

### Features

* **verdaccio:** overlay for directory apps and configurable max_body_size (ADR-040) ([1b59c40](https://github.com/vymarkov/k8s-homelab/commit/1b59c40a9cdf6af5b2469515c5f187e7ee841d0e))

## [0.8.0](https://github.com/vymarkov/k8s-homelab/compare/v0.7.0...v0.8.0) (2026-12-02)

### Features

* **argocd:** ADR-040 overlay values source for listed helm apps [skip ci] ([0ed0dc2](https://github.com/vymarkov/k8s-homelab/commit/0ed0dc299ffd971d049491a75253d742c71bc316))
* **examples:** ADR-040 overlay passthrough variables, off by default [skip ci] ([d6f57d0](https://github.com/vymarkov/k8s-homelab/commit/d6f57d0944a984f34ed9bc0986ae2a6e08cec4cf))
* **terraform:** ADR-040 overlay repo inputs and list generator [skip ci] ([8bee05f](https://github.com/vymarkov/k8s-homelab/commit/8bee05f38fcf34b0db764a54d0796e91d400cdf6))

### Bug Fixes

* **terraform:** ADR-040 send the GitHub token only to a GitHub overlay URL ([4732fb9](https://github.com/vymarkov/k8s-homelab/commit/4732fb9d779b5094d89449ed1e13041e8f6bb882))

## [0.7.0](https://github.com/vymarkov/k8s-homelab/compare/v0.6.0...v0.7.0) (2026-12-01)

### Features

* **t3-relay:** ADR-038 add end-to-end environment check to the smoke ([e220321](https://github.com/vymarkov/k8s-homelab/commit/e22032158024ac2021c584dcba984cc337532186))
* **t3-relay:** ADR-038 add k3d-only T3 Connect relay ([ec5b94d](https://github.com/vymarkov/k8s-homelab/commit/ec5b94d7a3eac4572beedd4d1107c882f39730cf))
* **t3-relay:** ADR-038 add operator egress and DNSConfig for tailnet hosts ([9c1cad4](https://github.com/vymarkov/k8s-homelab/commit/9c1cad40c4e0f50c6a5aeac3bb0204dc915a859f))
* **t3-relay:** create the relay objects in the main module [skip ci] ([8426cce](https://github.com/vymarkov/k8s-homelab/commit/8426cce3c7b83a5c851fe87baa148c12fadfd2eb))
* **t3-relay:** e2e checks the channel endpoint, tag survives slashes [skip ci] ([8bad5d9](https://github.com/vymarkov/k8s-homelab/commit/8bad5d9aa8ffe1b5bc9e0d1a862982471db8328f))
* **t3-relay:** pin the published relay image by digest ([0db011d](https://github.com/vymarkov/k8s-homelab/commit/0db011d984fe1cf0b946bfb8349d51f747c6cb58))
* **t3-relay:** run the CI image with channels on [skip ci] ([e2216a1](https://github.com/vymarkov/k8s-homelab/commit/e2216a149a4fe8bfbdf18489f1914639af47b885))

### Bug Fixes

* **t3-relay:** ADR-038 keep Tailscale ingress and cert across disable ([d2ea01a](https://github.com/vymarkov/k8s-homelab/commit/d2ea01a3bae936b64761dc95ab06248c6fb42294))
* **t3-relay:** ADR-038 restore previous Argo revision and harden smoke ([7e31690](https://github.com/vymarkov/k8s-homelab/commit/7e3169030cd1f6efb115c71085944010e8283f4a))
* **t3-relay:** ADR-038 ship ffi-rs musl binding in t3-cli image ([cdad24d](https://github.com/vymarkov/k8s-homelab/commit/cdad24df6e32f934685d45e59ec6386d07fca24e))
* **t3-relay:** pass env-connect when project create/list succeed ([2db9dab](https://github.com/vymarkov/k8s-homelab/commit/2db9dabaed2cbe7286c8d1249347c6b5743a247c))

## [0.6.0](https://github.com/vymarkov/k8s-homelab/compare/v0.5.1...v0.6.0) (2026-11-21)

### ⚠ BREAKING CHANGES

* **adr-034:** callers must stop passing pocketid_immich_callback_urls
and stop reading the two Immich outputs. The Immich client is no longer
managed by this module; manage it in the consumer or by hand.

### Features

* **adr-034:** optional consumer hooks for Backstage users, OTS sender and app overlays ([#123](https://github.com/vymarkov/k8s-homelab/issues/123)) ([83130aa](https://github.com/vymarkov/k8s-homelab/commit/83130aa71230985f9e5a6d2dd18aca4c2c08f232))

### Bug Fixes

* **adr-034:** keep User allowed on the GitHub catalog location until master drops it ([#123](https://github.com/vymarkov/k8s-homelab/issues/123)) ([13e3bdc](https://github.com/vymarkov/k8s-homelab/commit/13e3bdcfdf246040cf76292cca26c7fbf20247dc))
* **adr-034:** set the Backstage catalog orphan strategy to delete explicitly ([#123](https://github.com/vymarkov/k8s-homelab/issues/123)) ([b9b411e](https://github.com/vymarkov/k8s-homelab/commit/b9b411eb505329ca92d45d043c7bc35c2da1614f))

### Code Refactoring

* **adr-034:** drop the Immich Pocket ID client from the module ([#123](https://github.com/vymarkov/k8s-homelab/issues/123)) ([e635dc8](https://github.com/vymarkov/k8s-homelab/commit/e635dc8dd25913d05ade3d3165926f8ce8911c5c))

## [0.5.1](https://github.com/vymarkov/k8s-homelab/compare/v0.5.0...v0.5.1) (2026-11-21)

### Bug Fixes

* **ci:** drop allowed extras on both sides of the k3d overlay diff ([a277915](https://github.com/vymarkov/k8s-homelab/commit/a277915b103312f2874d3b9b312d33e1aeb0bb14))

## [0.5.0](https://github.com/vymarkov/k8s-homelab/compare/v0.4.1...v0.5.0) (2026-11-21)

### Features

* **terraform:** argocd_code_revision and code repo URL for root and ApplicationSets ([dea7ad7](https://github.com/vymarkov/k8s-homelab/commit/dea7ad7ed5c347d1aee996ebe220815ccd185a37))

### Bug Fixes

* **homepage:** restore empty proxmox.yaml stub to stop boot EACCES ([c9a93a8](https://github.com/vymarkov/k8s-homelab/commit/c9a93a8768ce2510b55d1c150f7e46e204265af6))
* **terraform:** gate Immich client, wire WORKER_DIR_URL, validate Argo inputs, build-check patches ([be6a54b](https://github.com/vymarkov/k8s-homelab/commit/be6a54b9aff6fb419fdd9e07e1896b3063bb69e6))
* **terraform:** pass dotfiles_repo_url to the cursor worker as DOTFILES_URL ([8416c9a](https://github.com/vymarkov/k8s-homelab/commit/8416c9a064aed39d340d05d5fbc189c92207d82a))

## [0.4.1](https://github.com/vymarkov/k8s-homelab/compare/v0.4.0...v0.4.1) (2026-11-20)

### Bug Fixes

* **check-features-overlays:** merge k3d overlay before comparing vs master ([0b0d2a5](https://github.com/vymarkov/k8s-homelab/commit/0b0d2a56db47ad93371a569c7e4a9790d83444d8))

## [0.4.0](https://github.com/vymarkov/k8s-homelab/compare/v0.3.0...v0.4.0) (2026-11-20)

### Features

* **cloudflare:** ADR-036 cloudflare-operator + token-gated public Atuin ([384a70c](https://github.com/vymarkov/k8s-homelab/commit/384a70ca09fcbe0272de55d1c76be75eabdc0f86))

### Bug Fixes

* **terraform:** validate base_domain and require Terraform 1.9 ([7291974](https://github.com/vymarkov/k8s-homelab/commit/729197425c5014bd46fee4888849a0e6b99237f3))

## [0.3.0](https://github.com/vymarkov/k8s-homelab/compare/v0.2.0...v0.3.0) (2026-11-15)

### Features

* **examples:** add minimal 1Password provider example ([57037d7](https://github.com/vymarkov/k8s-homelab/commit/57037d74acc1922f71a25a0372b2e30b4642fb31))
* **examples:** add onepassword justfile using the shared provision recipe ([3206bf0](https://github.com/vymarkov/k8s-homelab/commit/3206bf0d7a1f5d3267a1b593e89b7e7a20b90430))
* **examples:** default onepassword env to 1password-example; env is now an optional recipe arg ([5757d1f](https://github.com/vymarkov/k8s-homelab/commit/5757d1f17268451d96d109d5a4d6c8bf56955f93))
* **examples:** enable the SOPS Secrets Operator in onepassword (age key from 1Password) ([80cbfa4](https://github.com/vymarkov/k8s-homelab/commit/80cbfa4eb26cab3485c775b05591dc29b6dd8053))
* **examples:** run onepassword through the shared phased provision flow ([5616892](https://github.com/vymarkov/k8s-homelab/commit/56168926f0b603eb0f71d9bbe00d9a7447e05f8b))

### Bug Fixes

* **examples:** keep tailscale_dnsconfig off for the greenfield onepassword flow ([d8b0292](https://github.com/vymarkov/k8s-homelab/commit/d8b0292617f3852444d1610991f77b9657be8272))
* **examples:** make complete destroy drift-tolerant (best-effort pocketid, no refresh) ([f706841](https://github.com/vymarkov/k8s-homelab/commit/f706841a56d65d10ba732a3b0ba2dae65bcd144b))
* **examples:** make destroy cleanup survive an empty pocketid list; doc greenfield + vault name ([50d652f](https://github.com/vymarkov/k8s-homelab/commit/50d652ff9c1c6cf59e6052328b4cc77df6ff6c89))
* **examples:** trim 1Password field values and expose argocd outputs for the phased flow ([582c903](https://github.com/vymarkov/k8s-homelab/commit/582c903f9d3a63a173dbc8826707505f3726ca30))

## [0.2.0](https://github.com/vymarkov/k8s-homelab/compare/v0.1.3...v0.2.0) (2026-11-14)

### Features

* **dr:** add local k3d disaster recovery example ([4d51d9d](https://github.com/vymarkov/k8s-homelab/commit/4d51d9d15ed2bf202b72fa5894fa9ead9252e00c))

## [0.1.3](https://github.com/vymarkov/k8s-homelab/compare/v0.1.2...v0.1.3) (2026-11-11)

### Bug Fixes

* update actions-runner image digest to include just CLI ([d92cbb2](https://github.com/vymarkov/k8s-homelab/commit/d92cbb2d9e3f2ba00c103c270071a3572a4adecb))

## [0.1.2](https://github.com/vymarkov/k8s-homelab/compare/v0.1.1...v0.1.2) (2026-11-09)

### Bug Fixes

* **arc:** set DinD dockerd MTU to 1450 for gha-runners ([dc583c6](https://github.com/vymarkov/k8s-homelab/commit/dc583c61457f410d9f9cf61061750829c29e3ab9))

## [0.1.1](https://github.com/vymarkov/k8s-homelab/compare/v0.1.0...v0.1.1) (2026-11-09)

### Bug Fixes

* **ci:** keep hosted arm64 Buildx off host network ([4e82773](https://github.com/vymarkov/k8s-homelab/commit/4e82773a6266879dd8c11b20eb207062e19cbf4b))
* **ci:** run DevContainer workflows on ARC runners ([7e23b7e](https://github.com/vymarkov/k8s-homelab/commit/7e23b7e58ce07ff4b2d7d435ee856e4908ce1878))

# Changelog

Notable changes to this repository are documented in this file.

The format is produced by semantic-release (conventionalcommits preset).
Versioning starts at `v0.1.0` after the owner seeds that git tag (ADR-032).
