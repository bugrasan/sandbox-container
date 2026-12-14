# Token broker sidecar (BR-50): mints, refreshes, and serves GitHub App tokens.
# UID/GID 10015 differs from the agent (1000) and Squid (13) (BR-06).
FROM docker.io/library/debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends bash openssl curl jq socat ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid 10015 broker \
    && useradd --uid 10015 --gid 10015 --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin broker \
    && mkdir /run/broker /run/egress-broker \
    && chown 10015:10015 /run/broker \
    && [ "$(id -u broker)" = 10015 ]

COPY --chmod=0755 images/broker/gh-app-token images/broker/broker-entrypoint images/broker/broker-load-key images/broker/broker-health /usr/local/bin/

USER 10015:10015
ENTRYPOINT ["/usr/local/bin/broker-entrypoint"]
