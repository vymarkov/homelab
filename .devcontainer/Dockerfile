FROM mcr.microsoft.com/devcontainers/typescript-node:26-bookworm

# Flakes (github:… packages in devbox.json) + no sandbox (single-user store in build).
# `build-users-group = ` (empty) is required for single-user Nix: without it Nix
# still defaults to "nixbld" and refuses to build whenever the *caller* is uid 0
# (e.g. a container process that runs as root even though this store was
# installed single-user as `node` below) because root is not allowed to build
# directly without a configured build-users-group. That group is never created
# in this single-user install, so every build fails with "the group 'nixbld'
# specified in 'build-users-group' does not exist". Blanking the setting tells
# Nix to build directly as whichever uid invokes it — correct for a true
# single-user store and avoids provisioning a nixbld group/users for a daemon
# we deliberately do not run.
RUN mkdir -p /etc/nix && printf '%s\n' \
  'experimental-features = nix-command flakes' \
  'sandbox = false' \
  'build-users-group =' \
  > /etc/nix/nix.conf

RUN curl -fsSL https://get.jetify.com/devbox >> install_devbox.sh &&\
  chmod +x ./install_devbox.sh

# trigger rebuild when devbox version is changed
ENV DEVBOX_USE_VERSION=0.13.6

# GH_VERSION must satisfy the justfile's `check-gh-version` assert
# (gh_min_version = "^2.90.0") and should track devbox.json's `gh@` pin so the
# eget-installed /usr/local/bin/gh and the devbox-profile gh never disagree.
ENV EGET_VERSION=1.3.4 \
    JUST_VERSION=1.40.0 \
    GH_VERSION=2.92.0 \
    DIRENV_VERSION=2.37.1

# Install Devbox CLI as root; Nix + package bake run as node (single-user store).
RUN ./install_devbox.sh --force &&\
  devbox version &&\
  sudo chown -R node:node /usr/local/bin/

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
    curl -sSL "https://github.com/zyedidia/eget/releases/download/v${EGET_VERSION}/eget-${EGET_VERSION}-linux_${EGET_ARCH}.tar.gz" -o /tmp/eget.tar.gz; \
    tar -xzf /tmp/eget.tar.gz -C /tmp; \
    mv "/tmp/eget-${EGET_VERSION}-linux_${EGET_ARCH}/eget" /usr/local/bin/eget; \
    rm -rf /tmp/eget.tar.gz "/tmp/eget-${EGET_VERSION}-linux_${EGET_ARCH}"; \
    eget --version

# Install just, gh via eget at pinned versions (--asset tar.gz for gh to avoid interactive choice)
RUN mkdir -p /tmp/eget-install && cd /tmp/eget-install && \
    eget casey/just --tag ${JUST_VERSION} --to /usr/local/bin && \
    eget cli/cli --tag v${GH_VERSION} --asset tar.gz --to /usr/local/bin && \
    rm -rf /tmp/eget-install

# direnv: do not use christophermacgown Feature — it defaults architecture=amd64 and
# only "works" on arm64 hosts via qemu-user (CI arm runners fail with Exec format error).
RUN set -eux; \
    case "$(uname -m)" in \
      x86_64|amd64) DIRENV_ARCH=amd64 ;; \
      aarch64|arm64) DIRENV_ARCH=arm64 ;; \
      *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/direnv/direnv/releases/download/v${DIRENV_VERSION}/direnv.linux-${DIRENV_ARCH}" \
      -o /usr/local/bin/direnv; \
    chmod +x /usr/local/bin/direnv; \
    direnv version; \
    su -s /bin/bash node -c 'direnv hook bash' >> /home/node/.bashrc; \
    su -s /bin/bash node -c 'direnv hook zsh' >> /home/node/.zshrc; \
    chown node:node /home/node/.bashrc /home/node/.zshrc

# Put this repo's pinned Devbox toolchain (k3d, kubectl, yq, gh, etc.) on PATH
# for *every* process in the container, not only interactive shells and not
# only `devbox run -- …`. This must be an image-level `ENV`, not a
# .bashrc/.zshrc append: the Cloud Agent and the ADR-010 worker both drive
# this container with non-interactive shells (e.g. `bash -c "…"`), which
# never source .bashrc/.zshrc (those only run for interactive shells). `ENV`
# is set on the container's own environment table, so it applies regardless
# of shell type or invocation (`su node -c "…"`, `bash -c "…"`, a plain
# exec'd process, …). The justfile's top-level require()s need
# k3d/kubectl/yq to resolve for bare `just`.
#
# /workspace/.devbox/nix/profile/default/bin only exists once `devbox
# install`/`devbox run` has built it at least once for a given checkout
# (Cloud Agent: .cursor/install.sh; ADR-010 worker: start.sh pre-builds it);
# until then this PATH entry simply doesn't resolve anything (no error), and
# `devbox run -- just` always works regardless. /workspace is the checkout
# path used by both the Cloud Agent and the ADR-010 My Machines worker.
ENV PATH="/workspace/.devbox/nix/profile/default/bin:${PATH}"

# Default to the non-root worker/dev user. Single-user Nix + the Devbox
# project profile above are owned by `node`; running as root (the implicit
# default from the base image / the apt-get-root steps above) creates
# root-owned paths under /nix and .devbox that `node` later can't write to
# (EACCES). Callers that need root (dockerd via the docker-in-docker Feature
# entrypoint, `.cursor/install.sh` system-wide edits) use passwordless sudo
# (`node ALL=(root) NOPASSWD:ALL`, set by the upstream base image), or in the
# ADR-010 worker's case the Feature's own docker-init.sh, which already knows
# how to `sudo` dockerd up when invoked as a non-root user and then `exec`
# the given command — see terraform/modules/cursor-self-hosted-agents/main.tf.
USER node
WORKDIR /home/node
