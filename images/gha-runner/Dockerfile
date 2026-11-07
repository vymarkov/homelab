# Custom ARC runner: official actions-runner + Devbox (full root lock) + eget + DevPod.
# Build from repo root:
#   docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
ARG RUNNER_IMAGE=ghcr.io/actions/actions-runner:2.338.2@sha256:759a1d94a15b05941aba5196974ff43fe15b4cbba29b694b35cbc32a1166b232
FROM ${RUNNER_IMAGE}

ARG DEVPOD_VERSION=v0.6.15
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

USER runner
ENV USER=runner \
    HOME=/home/runner \
    DEVBOX_PROJECT_ROOT=/home/runner/devbox-env

# Single-user Nix (no daemon) + Devbox CLI
RUN curl -fsSL https://nixos.org/nix/install | sh -s -- --no-daemon \
  && . "$HOME/.nix-profile/etc/profile.d/nix.sh" \
  && curl -fsSL https://get.jetify.com/devbox | bash -s -- -f \
  && mkdir -p "$DEVBOX_PROJECT_ROOT"

COPY --chown=runner:runner devbox.json devbox.lock ${DEVBOX_PROJECT_ROOT}/
COPY --chown=runner:runner images/gha-runner/smoke.sh /usr/local/bin/gha-runner-smoke
# smoke.sh needs execute bit; COPY alone may not set it when owned as runner
USER root
RUN chmod 755 /usr/local/bin/gha-runner-smoke
USER runner

WORKDIR ${DEVBOX_PROJECT_ROOT}
RUN . "$HOME/.nix-profile/etc/profile.d/nix.sh" \
  && export PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH" \
  && devbox version \
  && devbox install \
  && test -d "$DEVBOX_PROJECT_ROOT/.devbox/nix/profile/default/bin"

# Non-login shells (GitHub Actions) must see Nix + Devbox profile bins
ENV PATH="/home/runner/devbox-env/.devbox/nix/profile/default/bin:/home/runner/.nix-profile/bin:/home/runner/.local/bin:/usr/local/bin:${PATH}" \
    NIX_PROFILES="/nix/var/nix/profiles/default /home/runner/.nix-profile" \
    NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    NIX_PATH=/nix/var/nix/profiles/per-user/runner/channels

WORKDIR /home/runner
# Keep default CMD/ENTRYPOINT from base (run.sh for ARC)
