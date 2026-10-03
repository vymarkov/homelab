# FROM mcr.microsoft.com/devcontainers/base:ubuntu
FROM mcr.microsoft.com/devcontainers/typescript-node:22-bookworm

RUN curl -fsSL https://get.jetify.com/devbox >> install_devbox.sh &&\
  chmod +x ./install_devbox.sh

# trigger rebuild when devbox version is changed
ENV DEVBOX_USE_VERSION=0.13.6

ENV EGET_VERSION=1.3.4 \
    JUST_VERSION=1.40.0 \
    GH_VERSION=2.69.0

RUN ./install_devbox.sh --force &&\
  devbox install || echo "do not fail docker build" &&\
  devbox version &&\
  sudo chown -R node:node /nix/ &&\
  sudo chown -R node:node /usr/local/bin/

RUN apt-get update && apt-get install -yq \
    stow \
    zsh

# Set zsh as the default shell for the node user
RUN chsh -s /usr/bin/zsh node

# Install eget at pinned version (asset: eget-VERSION-linux_{amd64,arm64}.tar.gz)
ARG TARGETARCH=amd64
RUN curl -sSL "https://github.com/zyedidia/eget/releases/download/v${EGET_VERSION}/eget-${EGET_VERSION}-linux_${TARGETARCH}.tar.gz" -o /tmp/eget.tar.gz && \
    tar -xzf /tmp/eget.tar.gz -C /tmp && \
    mv /tmp/eget-${EGET_VERSION}-linux_${TARGETARCH}/eget /usr/local/bin/eget && \
    rm -rf /tmp/eget.tar.gz /tmp/eget-${EGET_VERSION}-linux_${TARGETARCH}

# Install just, gh via eget at pinned versions (--asset tar.gz for gh to avoid interactive choice)
RUN mkdir -p /tmp/eget-install && cd /tmp/eget-install && \
    eget casey/just --tag ${JUST_VERSION} --to /usr/local/bin && \
    eget cli/cli --tag v${GH_VERSION} --asset tar.gz --to /usr/local/bin && \
    rm -rf /tmp/eget-install
