# Home Assistant add-on: Magpie
#
# The magpie binary is NOT baked into the image. It is fetched at first start
# into /data/bin/magpie (SHA-256 verified against the usemagpie.ai feed) and
# keeps itself up to date there (channel-controlled, full-package self-replace
# + in-place re-exec). This image only carries the runtime the Library's MCP
# servers need: node/npm/npx + uv/uvx + a python3 shim, on Debian 13.
FROM node:24.22.3-trixie-slim AS node
FROM ghcr.io/astral-sh/uv:0.13.7 AS uv

FROM debian:13-slim

LABEL org.opencontainers.image.title="Magpie" \
      org.opencontainers.image.description="One local gateway + MCP hub for every AI plan and agent (binary-separated wrapper)." \
      org.opencontainers.image.source="https://github.com/Chriser001/ha-addon-magpie" \
      org.opencontainers.image.licenses="MIT"

ARG APT_MIRROR=""
RUN if [ -n "$APT_MIRROR" ]; then \
        sed -i "s|deb.debian.org|${APT_MIRROR}|g" /etc/apt/sources.list.d/debian.sources; \
    fi \
    && apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl bash zstd \
    && rm -rf /var/lib/apt/lists/*

# Same runtimes as the upstream magpie image.
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
COPY --from=uv /uv /uvx /usr/local/bin/
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
    && printf '#!/bin/sh\nexec uv run --no-project --quiet python "$@"\n' > /usr/local/bin/python3 \
    && chmod 755 /usr/local/bin/python3 \
    && ln -s python3 /usr/local/bin/python

COPY run.sh /run.sh
RUN chmod 755 /run.sh

# Everything magpie writes lives in /data (the add-on's persistent volume):
# /data/bin/magpie, /data/config (XDG_CONFIG_HOME), /data/cache, /data/data,
# /data/state, /data/home. Supervisor's /data/options.json sits beside them.
ENV HOME=/data/home \
    XDG_CONFIG_HOME=/data/config \
    XDG_CACHE_HOME=/data/cache \
    XDG_DATA_HOME=/data/data \
    XDG_STATE_HOME=/data/state \
    MAGPIE_ADDR=0.0.0.0:3425 \
    MAGPIE_WEB_ADDR=0.0.0.0:3430 \
    MAGPIE_UPDATE_CHANNEL=stable \
    MAGPIE_NO_ACCOUNTS=1 \
    DO_NOT_TRACK=1 \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    UV_PYTHON_PREFERENCE=only-managed \
    UV_PYTHON=3.14

EXPOSE 3425 3430

ENTRYPOINT ["/run.sh"]
