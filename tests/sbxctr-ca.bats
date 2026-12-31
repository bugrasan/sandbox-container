#!/usr/bin/env bats
# Tests of `sbxctr config ca` (CF-76 to CF-79 of docs/spec-cli.md, AD-98); the
# certificate itself is checked in src/ca.rs, and its use in tests/live/ca.bats
# shellcheck disable=SC2030,SC2031,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  CA=$XDG_CONFIG_HOME/sbxctr/ca
  # no command of this file needs a project
  mkdir "$TMP/empty"
  cd "$TMP/empty" || return
  at 0
}

teardown() {
  teardown_fixture
}

# at <days> [<seconds>]: sets the clock to so much after 2027-01-01T12:00:00Z
at() {
  printf '#!/bin/sh\necho %s\n' $((1798804800 + $1 * 86400 + ${2:-0})) >"$TMP/stubs/date"
  chmod +x "$TMP/stubs/date"
}

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
inode_of() { stat -c %i "$1" 2>/dev/null || stat -f %i "$1"; }

@test "CF-76 CF-77 the first call makes the CA, and the next one keeps it" {
  export TZ=UTC
  run -0 --separate-stderr "$SCRIPT" config ca
  [ "$output" = "$CA/ca.pem Created until 2027-04-11, 100 days left" ]
  [ -z "$stderr" ]
  [ "$(ls -A "$CA")" = $'ca-key.pem\nca.pem' ]
  [ "$(mode_of "$CA")" = 700 ]
  [ "$(mode_of "$CA/ca-key.pem")" = 644 ]
  [ "$(mode_of "$CA/ca.pem")" = 644 ]
  grep -q 'PRIVATE KEY' "$CA/ca-key.pem"
  run ! grep -q 'PRIVATE KEY' "$CA/ca.pem"

  local before
  before=$(tree_sum "$CA")
  run -0 "$SCRIPT" cf ca
  [ "$output" = "$CA/ca.pem OK until 2027-04-11, 100 days left" ]
  [ "$(tree_sum "$CA")" = "$before" ]
}

@test "CF-77 the modes do not depend on the umask" {
  umask 077
  run -0 "$SCRIPT" config ca
  [ "$(mode_of "$CA/ca-key.pem")" = 644 ]
  [ "$(mode_of "$CA/ca.pem")" = 644 ]
  rm -r "$CA"
  umask 000
  run -0 "$SCRIPT" config ca
  [ "$(mode_of "$CA")" = 700 ]
}

@test "CF-78 --replace writes a new CA into the same files" {
  export TZ=UTC
  "$SCRIPT" config ca
  local key cert old
  key=$(inode_of "$CA/ca-key.pem") cert=$(inode_of "$CA/ca.pem") old=$(cat "$CA/ca.pem")
  at 10
  run -0 "$SCRIPT" config ca --replace
  [ "$output" = "$CA/ca.pem Updated until 2027-04-21, 100 days left" ]
  [ "$(inode_of "$CA/ca-key.pem")" = "$key" ]
  [ "$(inode_of "$CA/ca.pem")" = "$cert" ]
  [ "$(cat "$CA/ca.pem")" != "$old" ]
  [ "$(tail -n "$(wc -l <"$CA/ca.pem")" "$CA/ca-key.pem")" = "$(cat "$CA/ca.pem")" ]
}

@test "CF-79 from 30 days left on, the line is a warning; an expired CA is an error" {
  export TZ=UTC
  local hint="run 'sbxctr.sh config ca --replace'"
  "$SCRIPT" config ca
  at 69
  run -0 "$SCRIPT" config ca
  [ "$output" = "$CA/ca.pem OK until 2027-04-11, 31 days left" ]
  at 70
  run -0 "$SCRIPT" config ca
  [ "$output" = "$CA/ca.pem OK until 2027-04-11, 30 days left"$'\n'"hint: $hint" ]
  run -0 "$SCRIPT" config ca --console tty
  [[ $output == ' ! '* ]]
  # the last second
  at 100 -1
  run -0 "$SCRIPT" config ca
  [[ $output == *', 1 day left'* ]]
  at 100
  run -1 --separate-stderr "$SCRIPT" config ca
  [ -z "$output" ]
  [ "$stderr" = "sbxctr.sh: error: the CA expired on 2027-04-11"$'\n'"hint: $hint" ]
  run -0 "$SCRIPT" config ca --replace
  run -0 "$SCRIPT" config ca
  # the clock was ahead when the CA was made
  at 10
  run -1 --separate-stderr "$SCRIPT" config ca
  [ "$stderr" = "sbxctr.sh: error: the CA is not valid before 2027-04-11"$'\n'"hint: $hint" ]
}

@test "CF-77 a folder that others can open and a damaged file are refused until --replace" {
  local hint="hint: run 'sbxctr.sh config ca --replace'"
  "$SCRIPT" config ca
  chmod 710 "$CA"
  run -1 --separate-stderr "$SCRIPT" config ca
  [ "$stderr" = "sbxctr.sh: error: other users can open $CA, so they can know the key of the CA"$'\n'"$hint" ]
  "$SCRIPT" config ca --replace
  [ "$(mode_of "$CA")" = 700 ]

  : >"$CA/ca-key.pem"
  run -1 --separate-stderr "$SCRIPT" config ca
  [ "$stderr" = "sbxctr.sh: error: $CA/ca-key.pem is damaged"$'\n'"$hint" ]
  "$SCRIPT" config ca --replace
  # a lost certificate comes back from the file with the key
  local cert
  cert=$(cat "$CA/ca.pem")
  rm "$CA/ca.pem"
  "$SCRIPT" config ca
  [ "$(cat "$CA/ca.pem")" = "$cert" ]
}

@test "CF-76 usage errors change nothing" {
  run --separate-stderr "$SCRIPT" config ca --replace --replace
  [ "$status" -eq 2 ]
  [[ $stderr == "sbxctr.sh: error: config ca: --replace given twice"* ]]
  run --separate-stderr "$SCRIPT" config ca --user
  [ "$status" -eq 2 ]
  [[ $stderr == "sbxctr.sh: error: config ca: unknown option '--user'"* ]]
  [ ! -e "$CA" ]
}
