#!/usr/bin/env bash
# Builds the program under test before `bats tests`, so that the tests never run
# an old binary; SBXCTR_BIN names another program and skips the build
# shellcheck shell=bash
setup_suite() {
  [ -z "${SBXCTR_BIN-}" ] && command -v cargo >/dev/null || return 0
  cargo build --quiet --locked --profile bats --features test-hooks \
    --manifest-path "$BATS_TEST_DIRNAME/../Cargo.toml" >&2
}
