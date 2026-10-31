# ADR-026: Verdaccio 7.0.2 + verdaccio-aws-s3-storage 12.1.3.
FROM verdaccio/verdaccio:7.0.2@sha256:5623458a61100ff2c89526752e8ea2db58ae2d494fa202c18bf4a508ec46892c

USER root
ENV NODE_ENV=production
WORKDIR /verdaccio/plugins
RUN npm init --yes \
  && npm install --omit=dev --no-package-lock verdaccio-aws-s3-storage@12.1.3 \
  && chown -R 10001:65533 /verdaccio/plugins

USER verdaccio
WORKDIR /opt/verdaccio
