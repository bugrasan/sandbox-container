# Agent image (IMG-03): the published base image plus what ARC-01 and the acceptance tests need.
# The base image has no socat, dig, ip, or xxd.
# BASE_IMAGE: another base for local builds (key base_image in [container.agent])
ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest
FROM ${BASE_IMAGE}

USER root
ENV DEBIAN_FRONTEND=noninteractive

# socat: egress bridge; dnsutils, iproute2, xxd: acceptance tests (AT-07, AT-09)
# sudo is removed: the agent image ships no sudo or setuid helpers (HRD-02)
RUN apt-get update \
    && apt-get install -y --no-install-recommends socat dnsutils iproute2 xxd \
    && SUDO_FORCE_REMOVE=yes apt-get purge -y sudo \
    && apt-get autoremove -y \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Docker (GAP-04): give vscode the host user's IDs, so files the agent writes
# in the repo belong to that user; -o allows IDs that exist already. No-op at
# 1000:1000. Files outside /home/vscode keep the old owner (tech debt)
ARG AGENT_UID=1000
ARG AGENT_GID=1000
RUN changed=0 \
    && if [ "$(id -g vscode)" != "$AGENT_GID" ]; then groupmod -o -g "$AGENT_GID" vscode && changed=1; fi \
    && if [ "$(id -u vscode)" != "$AGENT_UID" ]; then usermod -o -u "$AGENT_UID" vscode && changed=1; fi \
    && if [ "$changed" = 1 ]; then chown -R vscode:vscode /home/vscode; fi

# Token broker client (AGT-01 to AGT-04): git and gh read the current token
# from the broker socket; with the broker off, both behave as before (AGT-05).
# The system git config is a convenience, not a control (AGT-06)
COPY --chmod=0755 images/broker/gh-token-client /usr/local/bin/gh-token-client
RUN real_gh=$(command -v gh || true) \
    && if [ -n "$real_gh" ] && [ "$real_gh" != /usr/local/bin/gh ]; then \
         printf '#!/bin/sh\nGH_REAL=%s exec /usr/local/bin/gh-token-client gh "$@"\n' "$real_gh" > /usr/local/bin/gh \
         && chmod 0755 /usr/local/bin/gh; \
       fi \
    && git config --system --add credential.helper '' \
    && git config --system --add credential.helper '!/usr/local/bin/gh-token-client credential'
ENV GH_BROKER_SOCK=/run/broker/token.sock GH_TOKEN_HOST=github.com

USER vscode
