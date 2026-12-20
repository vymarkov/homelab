# Artifact image for the Hermes Vaultwarden secret source (ADR-053).
# It holds only artifacts, never runs as the Hermes pod: an initContainer copies
# /artifacts into an emptyDir. Build from this directory (verdaccio pattern).
#   docker build -t hermes-vaultwarden-source:local images/hermes-vaultwarden-source
ARG BASE=debian@sha256:353279db7fe205451ab3aaf24621c31ce51c344b72fc8a1e9e8003dc03833747
ARG MISE_VERSION=2026.12.6
ARG MISE_SHA256=073b574ef96a105ce36b0a7cfd714f5f2030b4da6639a5189e08cf95d32377a8
ARG PLUGIN_COMMIT=37c1fd69fb0a1167b93c6a1ea7078b7c86ee3c3a
ARG BW_LICENSE_SHA256=b98fbb37db5b23bc5cfdcd16793206a5a7120a7b01f75374e5e0888376e4691c

FROM ${BASE} AS build
ARG MISE_VERSION
ARG MISE_SHA256
ARG PLUGIN_COMMIT
ARG BW_LICENSE_SHA256
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git unzip xz-utils \
 && rm -rf /var/lib/apt/lists/*

# mise, pinned by version and SHA-256 (not the unpinned mise.run installer).
RUN curl -fsSL -o /tmp/mise.tar.gz "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-x64.tar.gz" \
 && echo "${MISE_SHA256}  /tmp/mise.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/mise.tar.gz -C /tmp \
 && install -m 0755 "$(find /tmp -type f -name mise -path '*/bin/*' | head -1)" /usr/local/bin/mise \
 && rm -rf /tmp/mise.tar.gz /tmp/mise* \
 && mise --version

WORKDIR /opt/bw
COPY mise.toml mise.lock ./
ENV MISE_DATA_DIR=/opt/mise MISE_CACHE_DIR=/tmp/mise-cache
RUN mise trust --yes mise.toml && mise install --locked \
 && install -d /out/bin \
 && install -m 0755 "$(mise exec -- which bw)" /out/bin/bw \
 && /out/bin/bw --version

# Plugin at a pinned commit; the build fails if the checkout is not that commit.
RUN git clone --quiet https://github.com/cdalvaro/hermes-vaultwarden-secret-source /tmp/plugin \
 && cd /tmp/plugin \
 && git checkout --quiet --detach "${PLUGIN_COMMIT}" \
 && test "$(git rev-parse HEAD)" = "${PLUGIN_COMMIT}" \
 && install -d /out/plugin/vaultwarden-secret-source \
 && cp plugin.yaml __init__.py _config.py _runtime.py vaultwarden_source.py LICENSE \
      /out/plugin/vaultwarden-secret-source/ \
 && rm -rf /tmp/plugin

# Licence texts shipped with the OSS bw binary (GPLv3 notice, section 6 source offer).
RUN install -d /out/licenses \
 && curl -fsSL -o /out/licenses/bitwarden-LICENSE_GPL.txt \
      https://raw.githubusercontent.com/bitwarden/clients/cli-v2026.6.0/LICENSE_GPL.txt \
 && echo "${BW_LICENSE_SHA256}  /out/licenses/bitwarden-LICENSE_GPL.txt" | sha256sum -c - \
 && printf '%s\n' \
    "bw (OSS build, bitwarden/clients cli-v2026.6.0) is licensed under GPLv3." \
    "Corresponding source: https://github.com/bitwarden/clients/tree/cli-v2026.6.0" \
    "Plugin: cdalvaro/hermes-vaultwarden-secret-source at commit ${PLUGIN_COMMIT} (MIT, see plugin/vaultwarden-secret-source/LICENSE)." \
    > /out/licenses/NOTICE.txt

COPY check.py /out/check/check.py
RUN chmod 0755 /out/check/check.py \
 && mkdir -p /artifacts && cp -a /out/. /artifacts/

FROM ${BASE}
LABEL org.opencontainers.image.title="hermes-vaultwarden-source" \
      org.opencontainers.image.description="Artifacts for the Hermes Vaultwarden secret source (ADR-053): OSS bw, plugin at a pinned commit, credential check, licences. Corresponding source: https://github.com/bitwarden/clients/tree/cli-v2026.6.0" \
      org.opencontainers.image.licenses="GPL-3.0-only AND MIT"
COPY --from=build /artifacts /artifacts
CMD ["/bin/sh", "-c", "ls -R /artifacts"]
