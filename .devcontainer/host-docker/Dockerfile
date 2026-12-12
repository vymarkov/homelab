# Prebuilt image (all tools, GHCR cache) plus one Feature, instead of a rebuild.
# docker-outside-of-docker skips its setup when docker-init.sh exists, and the
# image ships DinD's copy (which starts a nested dockerd), so drop it here.
FROM ghcr.io/vymarkov/k8s-homelab/devcontainer:master
USER root
RUN rm -f /usr/local/share/docker-init.sh
USER node
