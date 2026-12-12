# Custom ARC runner: official actions-runner + mise (root mise.lock) + eget + DevPod.
# Build from repo root:
#   docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
ARG RUNNER_IMAGE=ghcr.io/actions/actions-runner:2.338.2@sha256:759a1d94a15b05941aba5196974ff43fe15b4cbba29b694b35cbc32a1166b232
FROM ${RUNNER_IMAGE}

ARG DEVPOD_VERSION=v0.6.15
ARG MISE_VERSION=2026.12.6
USER root
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
  && apt-get install -y --no-install-recommends xz-utils \
  && rm -rf /var/lib/apt/lists/*

# eget + DevPod on a PATH segment that survives non-login Actions shells
RUN curl -fsSL -o /tmp/eget.sh https://zyedidia.github.io/eget.sh \
  && bash /tmp/eget.sh \
  && mv ./eget /usr/local/bin/eget \
  && chmod 755 /usr/local/bin/eget \
  && eget "https://github.com/loft-sh/devpod/releases/download/${DEVPOD_VERSION}/devpod-linux-amd64" \
       --to /usr/local/bin/devpod \
  && chmod 755 /usr/local/bin/devpod \
  && rm -f /tmp/eget.sh \
  && eget --version \
  && devpod version

RUN curl -fsSL https://mise.run | MISE_VERSION="v${MISE_VERSION}" MISE_INSTALL_PATH=/usr/local/bin/mise sh \
  && mise --version

USER runner
ENV USER=runner \
    HOME=/home/runner \
    MISE_DATA_DIR=/home/runner/.local/share/mise \
    MISE_GLOBAL_CONFIG_FILE=/home/runner/mise-env/mise.toml

COPY --chown=runner:runner mise.toml mise.lock /home/runner/mise-env/
COPY --chown=runner:runner images/gha-runner/smoke.sh /usr/local/bin/gha-runner-smoke
# smoke.sh needs execute bit; COPY alone may not set it when owned as runner
USER root
RUN chmod 755 /usr/local/bin/gha-runner-smoke
USER runner

# Install from the directory that holds mise.lock so --locked reads it.
WORKDIR /home/runner/mise-env
RUN mise trust --yes mise.toml && mise install --locked

# Non-login shells (GitHub Actions) must see the mise shims; the global config
# above makes them resolve the pinned versions from any directory.
ENV PATH="/home/runner/.local/share/mise/shims:/home/runner/.local/bin:/usr/local/bin:${PATH}"

WORKDIR /home/runner
# Keep default CMD/ENTRYPOINT from base (run.sh for ARC)
