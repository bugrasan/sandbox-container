# Agent image (IMG-03): the published base image plus what the acceptance tests need.
# The base image has no dig, ip, or xxd.
# BASE_IMAGE: another base for local builds (key base_image in [agent])
ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest
FROM ${BASE_IMAGE}

USER root
ENV DEBIAN_FRONTEND=noninteractive

# dnsutils, iproute2, xxd: acceptance tests (AT-07, AT-09)
# sudo is removed: the agent image ships no sudo or setuid helpers (HRD-02)
RUN apt-get update \
    && apt-get install -y --no-install-recommends dnsutils iproute2 xxd \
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

USER vscode
