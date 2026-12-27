#!/usr/bin/env bash
# Install the static Kata release and make its shim visible to Docker;
# Docker resolves io.containerd.kata.v2 to containerd-shim-kata-v2 on the PATH
set -euo pipefail
ls -l /dev/kvm
sudo modprobe vhost_vsock
url=https://github.com/kata-containers/kata-containers/releases/download
curl -fsSL "$url/$KATA_VERSION/kata-static-$KATA_VERSION-amd64.tar.zst" -o /tmp/kata.tar.zst
echo "$KATA_SHA256  /tmp/kata.tar.zst" | sha256sum -c
sudo tar --zstd -xf /tmp/kata.tar.zst -C /
find /opt/kata -name 'containerd-shim-kata*' -o -name 'kata-runtime' -o -name 'configuration*.toml' | sort
shim=$(find /opt/kata -name containerd-shim-kata-v2 | sort | head -1)
sudo ln -sf "$shim" /usr/bin/containerd-shim-kata-v2
"$shim" --version
docker version --format 'docker {{.Server.Version}}'
sudo docker pull -q ghcr.io/bugrasan/sbx-proxy:1
echo "host kernel:  $(uname -r)"
echo "guest kernel: $(sudo docker run --rm --runtime io.containerd.kata.v2 ghcr.io/bugrasan/sbx-proxy:1 uname -r)"
