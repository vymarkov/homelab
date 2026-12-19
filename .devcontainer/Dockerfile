FROM mcr.microsoft.com/devcontainers/typescript-node:26-bookworm

# Links a newly created GHCR package to this repo (GITHUB_TOKEN write).
# Existing PAT-created packages still need Manage Actions access.
LABEL org.opencontainers.image.source=https://github.com/vymarkov/homelab

ENV EGET_VERSION=1.3.4 \
    STARSHIP_VERSION=1.27.0

USER node
ENV HOME=/home/node \
    USER=node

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

# Install starship via eget (not a mise tool). --asset musl: it ships both gnu
# and musl tarballs on x86_64.
RUN mkdir -p /tmp/eget-install && cd /tmp/eget-install && \
    eget starship/starship --tag v${STARSHIP_VERSION} --asset musl --to /usr/local/bin && \
    starship --version && \
    rm -rf /tmp/eget-install

# mise shims for non-interactive shells; filled by post-create `mise install`.
ENV PATH="/home/node/.local/share/mise/shims:${PATH}"

# mise installs tools as node, but the image's cache parent is owned by root.
RUN install -d -o node -g node /home/node/.cache/mise

# The cursor-agent feature installs as root and leaves root-owned files in
# ~/.cursor; its onCreate hook then moves that dir aside as node. On overlayfs
# (plain Docker overlay2, e.g. a fresh DevPod VM) mv falls back to copy+delete
# and fails with "Permission denied" inside a root-owned dir. A node-owned dir
# lets the delete succeed.
RUN install -d -o node -g node /home/node/.cursor

USER node
WORKDIR /home/node
