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

COPY --chmod=0755 images/proxy/proxy-start images/proxy/proxy-credential /usr/local/bin/
# The whole setup (AD-99); sbxctr mounts single files over it. The folder comes
# first: Docker's builder would give a new one the mode of the files
RUN mkdir -m 0755 /config
COPY --chmod=0644 images/proxy/squid.conf images/proxy/mode.conf images/proxy/allowed-hosts images/proxy/credential-hosts /config/
# The answer for a host without a credential (deny_info in squid.conf)
COPY --chmod=0644 images/proxy/ERR_SBX_NO_CREDENTIAL /usr/share/squid/errors/templates/

USER 13:13
# Fail the build if Squid cannot read its files
RUN [ -r /config/squid.conf ] && [ -r /config/mode.conf ] && [ -r /config/allowed-hosts ] && [ -r /config/credential-hosts ] \
    && [ -r /usr/share/squid/errors/templates/ERR_SBX_NO_CREDENTIAL ]
# CMD, not ENTRYPOINT: `proxy-restart` runs its own command
CMD ["proxy-start"]
