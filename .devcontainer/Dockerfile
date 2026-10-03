# FROM mcr.microsoft.com/devcontainers/base:ubuntu
FROM mcr.microsoft.com/devcontainers/typescript-node:22-bookworm

RUN curl -fsSL https://get.jetify.com/devbox >> install_devbox.sh &&\
  chmod +x ./install_devbox.sh

# trigger rebuild when devbox version is changed
ENV DEVBOX_USE_VERSION=0.13.6

ENV EGET_VERSION=1.3.4 \
    JUST_VERSION=1.40.0 \
    GH_VERSION=2.69.0 \
    DIRENV_VERSION=2.37.1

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

# Install eget for the *build* arch. useNativeRunner builds omit --platform, so
# BuildKit TARGETARCH often stays at the Dockerfile default (amd64) on arm64
# runners — detect with uname instead (asset: eget-VERSION-linux_{amd64,arm64}).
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
