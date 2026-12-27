#!/usr/bin/env bash
# Build one prototype to /tmp/sbxproto and print the clean build time and size
set -euo pipefail
cd "$(dirname "$0")/../$1"
start=$(date +%s)
case $1 in
  go) CGO_ENABLED=0 go build -ldflags '-s -w' -o /tmp/sbxproto . ;;
  rust) cargo build --release --locked && cp target/release/sbxproto /tmp/sbxproto && strip /tmp/sbxproto ;;
esac
echo "build: $(($(date +%s) - start)) s, $(stat -c %s /tmp/sbxproto) bytes"
