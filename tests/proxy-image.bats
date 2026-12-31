#!/usr/bin/env bats
# Tests of the credential helper of the proxy image (images/proxy/proxy-credential,
# AD-95) without a container; tests/live/proxy-image.bats tests the image
# shellcheck disable=SC2016,SC2030,SC2031

bats_require_minimum_version 1.5.0

setup() {
  HELPER=$BATS_TEST_DIRNAME/../images/proxy/proxy-credential
  DIR=$BATS_TEST_TMPDIR/credentials
  mkdir "$DIR"
  printf '%s\n' 'api.anthropic.com Authorization: Bearer tok-A' \
    'github.com Authorization: Basic eDp0b2stQg==' \
    'key.test X-Api-Key: tok-C' end >"$DIR/credentials"
}

# ask_lines <line>...: the answers of one helper process, messages in $stderr
ask_lines() {
  run --separate-stderr sh -c 'd=$1; shift; printf "%s\n" "$@" | "$0" "$d"' "$HELPER" "$DIR" "$@"
  [ "$status" -eq 0 ]
}

# ask <host>...: the same for requests whose three names agree
ask() {
  local h names=()
  for h in "$@"; do names+=("$h $h $h"); done
  ask_lines "${names[@]}"
}

# refused <text of the message>: no host gets a credential, and the message does
# not show the credential
refused() {
  ask api.anthropic.com github.com
  [ "$output" = $'ERR\nERR' ]
  [[ $stderr == *"$1"* ]]
  [[ $stderr != *tok-* && $stderr != *eDp* ]]
}

@test "each host gets its own header" {
  ask api.anthropic.com github.com key.test
  [ "${lines[0]}" = 'OK sbxauth_="Bearer tok-A"' ]
  [ "${lines[1]}" = 'OK sbxauth_="Basic eDp0b2stQg=="' ]
  [ "${lines[2]}" = 'OK sbxkey_="tok-C"' ]
  [ -z "$stderr" ]
}

@test "a further word of Squid is ignored, and TLS without a name is fine" {
  ask_lines 'github.com github.com - -' 'github.com github.com github.com x'
  [ "$output" = $'OK sbxauth_="Basic eDp0b2stQg=="\nOK sbxauth_="Basic eDp0b2stQg=="' ]
}

@test "AD-102 names that differ get no credential" {
  ask_lines 'github.com evil.test evil.test' 'github.com evil.test github.com' \
    'github.com github.com evil.test' 'github.com - github.com' 'github.com' \
    'evil.test github.com github.com' 'github.com  github.com'
  [ "$output" = $'ERR\nERR\nERR\nERR\nERR\nERR\nERR' ]
  [ -z "$stderr" ]
}

@test "only the exact host name gets a credential" {
  local h
  for h in evil.test api.github.com github.com.evil.test xgithub.com github.com. \
    GitHub.com ../credentials '*' '.*' end '' github; do
    ask "$h"
    [ "$output" = ERR ] || { echo "host '$h': $output" >&2; return 1; }
  done
}

@test "without a file there is no credential, and a new file needs no restart" {
  mv "$DIR/credentials" "$BATS_TEST_TMPDIR/later"
  mkfifo "$BATS_TEST_TMPDIR/in"
  "$HELPER" "$DIR" <"$BATS_TEST_TMPDIR/in" >"$BATS_TEST_TMPDIR/out" 3>&- &
  exec 4>"$BATS_TEST_TMPDIR/in"
  echo github.com github.com github.com >&4
  until [ -s "$BATS_TEST_TMPDIR/out" ]; do sleep 0.05; done
  mv "$BATS_TEST_TMPDIR/later" "$DIR/credentials"
  echo github.com github.com github.com >&4
  exec 4>&-
  wait $!
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = $'ERR\nOK sbxauth_="Basic eDp0b2stQg=="' ]
}

@test "a file without end gives no credential" {
  sed -i.bak '$d' "$DIR/credentials"
  ask api.anthropic.com github.com
  [ "$output" = $'ERR\nERR' ]
  # cut off in the last line, which has no newline then
  printf 'github.com Authorization: Basic eDp0' >"$DIR/credentials"
  ask github.com
  [ "$output" = ERR ]
}

@test "a file with only end, or an empty one, gives no credential" {
  echo end >"$DIR/credentials"
  ask github.com
  [ "$output" = ERR ]
  : >"$DIR/credentials"
  ask github.com
  [ "$output" = ERR ]
}

@test "one bad line refuses all credentials, and the message names only the line" {
  local bad
  for bad in 'x.test Cookie: tok-X' 'x.test Authorization:tok-X' 'x.test Authorization: ' \
    'X.test X-Api-Key: tok-X' '../x X-Api-Key: tok-X' ' X-Api-Key: tok-X' '' \
    'x.test X-Api-Key: tok-"X' 'x.test X-Api-Key: tok-\X' $'x.test X-Api-Key: tok-X\r' \
    $'x.test X-Api-Key: tok-X\tY' 'x.test X-Api-Key: tok-Xé' 'x.test'; do
    printf '%s\n' 'github.com Authorization: Basic eDp0b2stQg==' "$bad" \
      'api.anthropic.com Authorization: Bearer tok-A' end >"$DIR/credentials"
    refused 'line 2 of' || { echo "line: $bad" >&2; return 1; }
  done
}

@test "a host that is named twice, and a line after end, are bad lines" {
  printf '%s\n' 'github.com Authorization: Basic eDp0b2stQg==' \
    'github.com X-Api-Key: tok-X' end >"$DIR/credentials"
  ask github.com
  [ "$output" = ERR ]
  [[ $stderr == *'line 2 of '*'names a host again'* ]]
  printf '%s\n' end 'github.com X-Api-Key: tok-X' >"$DIR/credentials"
  refused 'line 2 of'
}
