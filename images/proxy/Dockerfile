# Proxy (IMG-01): Squid on the slim Debian base image.
# squid-openssl, because the package squid (GnuTLS) cannot intercept TLS and
# accepts forged server certificates (AD-95).
# Debian's `proxy` account is UID/GID 13, which sbxctr relies on (IMG-04).
FROM docker.io/library/debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends squid-openssl \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Fail the build if the UID assumption of IMG-04 does not hold, or if Squid is
# not the OpenSSL build
RUN [ "$(id -u proxy)" = 13 ] && [ "$(id -g proxy)" = 13 ] && squid --version | grep -q -- --with-openssl

COPY --chmod=0755 images/proxy/proxy-start images/proxy/proxy-token /usr/local/bin/
# The whole setup (AD-99); sbxctr mounts single files over it
COPY --chmod=0644 images/proxy/squid.conf images/proxy/allowed-hosts /config/

USER 13:13
# CMD, not ENTRYPOINT: `proxy-restart` runs its own command
CMD ["proxy-start"]
