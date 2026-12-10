# ADR-026: Verdaccio 7.0.2 + verdaccio-aws-s3-storage 12.1.3.
# Plugin must be a directory named verdaccio-aws-s3-storage under plugins/
# (not node_modules); otherwise 7.0.2 falls back to local-storage.
FROM verdaccio/verdaccio:7.0.2@sha256:5623458a61100ff2c89526752e8ea2db58ae2d494fa202c18bf4a508ec46892c

USER root
ENV NODE_ENV=production
WORKDIR /verdaccio/plugins
RUN npm pack verdaccio-aws-s3-storage@12.1.3 \
  && mkdir -p verdaccio-aws-s3-storage \
  && tar -xzf verdaccio-aws-s3-storage-*.tgz -C verdaccio-aws-s3-storage --strip-components=1 \
  && rm -f verdaccio-aws-s3-storage-*.tgz \
  && cd verdaccio-aws-s3-storage \
  && npm install --omit=dev --no-package-lock \
  && chown -R 10001:65533 /verdaccio/plugins

USER verdaccio
WORKDIR /opt/verdaccio
