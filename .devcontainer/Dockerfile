FROM mcr.microsoft.com/devcontainers/typescript-node:26-bookworm

# Links a newly created GHCR package to this repo (GITHUB_TOKEN write).
# Existing PAT-created packages still need Manage Actions access.
LABEL org.opencontainers.image.source=https://github.com/vymarkov/k8s-homelab

# Flakes (github:… packages in devbox.json) + no sandbox (single-user store in build).
# Empty build-users-group so uid 0 can build; this image has no nixbld group.
RUN mkdir -p /etc/nix && printf '%s\n' \
  'experimental-features = nix-command flakes' \
  'sandbox = false' \
  'build-users-group =' \
  > /etc/nix/nix.conf

# trigger rebuild when devbox version is changed
ENV DEVBOX_USE_VERSION=0.13.6

# GitHub release-asset TLS from nested DinD has stalled ~300s then curl 35.
# Skip the jetify installer (its curl has no timeout) and retry the tarball.

ENV EGET_VERSION=1.3.4 \
    JUST_VERSION=1.40.0 \
    STARSHIP_VERSION=1.27.0 \
    GH_VERSION=2.92.0 \
    DIRENV_VERSION=2.37.1

# Install Devbox CLI as root; Nix + package bake run as node (single-user store).
RUN set -eux; \
  case "$(uname -m)" in \
    x86_64|amd64) arch=amd64 ;; \
    aarch64|arm64) arch=arm64 ;; \
    *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
  esac; \
  curl -fL --retry 8 --retry-all-errors --retry-delay 3 \
    --connect-timeout 20 --max-time 90 --retry-max-time 240 \
    -o /tmp/devbox.tgz \
    "https://github.com/jetify-com/devbox/releases/download/${DEVBOX_USE_VERSION}/devbox_${DEVBOX_USE_VERSION}_linux_${arch}.tar.gz"; \
  tar -xzf /tmp/devbox.tgz -C /usr/local/bin devbox; \
  rm -f /tmp/devbox.tgz; \
  devbox version; \
  chown -R node:node /usr/local/bin/

USER node
ENV HOME=/home/node \
    USER=node \
    DEVBOX_NO_PROMPT=1

# Single-user Nix. Creates /nix owned by node. install.sh only sources this profile.
RUN set -eux; \
  curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install.sh; \
  sh /tmp/nix-install.sh --no-daemon; \
  rm -f /tmp/nix-install.sh; \
  . "$HOME/.nix-profile/etc/profile.d/nix.sh"; \
  nix --version

ENV PATH="/home/node/.nix-profile/bin:${PATH}"

# Materialize the pinned toolchain into /nix/store. Staging is throwaway; the
# workspace mount at runtime supplies its own devbox.json/lock.
COPY --chown=node:node devbox.json /tmp/devbox-bake/devbox.json
COPY --chown=node:node devbox.lock /tmp/devbox-bake/devbox.lock
COPY --chown=node:node .env.example /tmp/devbox-bake/.env.example

WORKDIR /tmp/devbox-bake
RUN set -eux; \
  cp .env.example .env; \
  . "$HOME/.nix-profile/etc/profile.d/nix.sh"; \
  devbox install; \
  cd /; \
  rm -rf /tmp/devbox-bake

USER root
WORKDIR /

RUN apt-get update && apt-get install -yq \
    stow \
    zsh

# Set zsh as the default shell for the node user
RUN chsh -s /usr/bin/zsh node

RUN set -eux; \
    case "$(uname -m)" in \
      x86_64|amd64) EGET_ARCH=amd64 ;; \
      aarch64|arm64) EGET_ARCH=arm64 ;; \
      *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl -fL --retry 8 --retry-all-errors --retry-delay 3 \
      --connect-timeout 20 --max-time 90 --retry-max-time 240 \
      "https://github.com/zyedidia/eget/releases/download/v${EGET_VERSION}/eget-${EGET_VERSION}-linux_${EGET_ARCH}.tar.gz" \
      -o /tmp/eget.tar.gz; \
    tar -xzf /tmp/eget.tar.gz -C /tmp; \
    mv "/tmp/eget-${EGET_VERSION}-linux_${EGET_ARCH}/eget" /usr/local/bin/eget; \
    rm -rf /tmp/eget.tar.gz "/tmp/eget-${EGET_VERSION}-linux_${EGET_ARCH}"; \
    eget --version

# Install just, gh, starship via eget at pinned versions (--asset tar.gz for gh to avoid interactive choice;
# --asset musl for starship, which ships both gnu and musl tarballs on x86_64)
RUN mkdir -p /tmp/eget-install && cd /tmp/eget-install && \
    eget casey/just --tag ${JUST_VERSION} --to /usr/local/bin && \
    eget cli/cli --tag v${GH_VERSION} --asset tar.gz --to /usr/local/bin && \
    eget starship/starship --tag v${STARSHIP_VERSION} --asset musl --to /usr/local/bin && \
    starship --version && \
    rm -rf /tmp/eget-install

# direnv: do not use christophermacgown Feature — it defaults architecture=amd64 and
# only "works" on arm64 hosts via qemu-user (CI arm runners fail with Exec format error).
RUN set -eux; \
    case "$(uname -m)" in \
      x86_64|amd64) DIRENV_ARCH=amd64 ;; \
      aarch64|arm64) DIRENV_ARCH=arm64 ;; \
      *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 8 --retry-all-errors --retry-delay 3 \
      --connect-timeout 20 --max-time 90 --retry-max-time 240 \
      "https://github.com/direnv/direnv/releases/download/v${DIRENV_VERSION}/direnv.linux-${DIRENV_ARCH}" \
      -o /usr/local/bin/direnv; \
    chmod +x /usr/local/bin/direnv; \
    direnv version; \
    su -s /bin/bash node -c 'direnv hook bash' >> /home/node/.bashrc; \
    su -s /bin/bash node -c 'direnv hook zsh' >> /home/node/.zshrc; \
    chown node:node /home/node/.bashrc /home/node/.zshrc

# Non-interactive shells never source .bashrc; ENV puts the Devbox profile on PATH.
# The profile dir may be missing until devbox install; a missing PATH entry is harmless.
ENV PATH="/workspace/.devbox/nix/profile/default/bin:${PATH}"

USER node
WORKDIR /home/node
