#!/usr/bin/env bats
# Tests of the CA (CF-76 to CF-81 of docs/spec-cli.md, AD-98); the
# certificate itself is checked in src/ca.rs, and its use in tests/live/ca.bats
# shellcheck disable=SC2016,SC2030,SC2031,SC2154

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

# --- the CA in the life cycle ---

# in_project <days>: into the project of the fixture, <days> after the CA was made
in_project() {
  cd "$DEMO" || return
  at "$1"
}

# Runs up on a terminal and types $1 at its question; sets output and status. The
# input ends after up, as a terminal stays open, too
up_answer() {
  local out=$TMP/tty.out i
  : >"$out"
  rm -f "$TMP/tty.end"
  {
    for ((i = 0; i < 400; i++)); do
      ! grep -qF '[y/N]' "$out" || break
      command -p sleep 0.05
    done
    echo "$1"
    for ((i = 0; i < 400; i++)); do
      [ ! -e "$TMP/tty.end" ] || break
      command -p sleep 0.05
    done
  } | { run_in_tty "'$SCRIPT' up --console plain" >"$out" && status=0 || status=$?
    touch "$TMP/tty.end"; exit "$status"; } && status=0 || status=$?
  output=$(<"$out")
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

HINT="run 'sbxctr.sh config ca --replace'"

@test "CF-80 AD-98 up makes the CA; the proxy gets the key, the agent only the certificate" {
  in_project 0
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output == "$CA/ca.pem Created until "* ]]
  created_opt proxy mount | grep -qxF "type=bind,source=$CA/ca-key.pem,target=/ca/ca-key.pem,ro"
  created_opt agent mount | grep -qxF "type=bind,source=$CA/ca.pem,target=/etc/ssl/certs/ca-certificates.crt,ro"
  run ! grep -q 'ca-key' <(created agent)
  local v
  for v in SSL_CERT_FILE GIT_SSL_CAINFO NODE_EXTRA_CA_CERTS REQUESTS_CA_BUNDLE; do
    created_opt agent env | grep -qxF "$v=/etc/ssl/certs/ca-certificates.crt"
  done
  # with more than 30 days left, up and start say nothing about it
  at 69
  : >"$STUB_LOG"
  sbx up
  [[ $output$stderr != *ca.pem* && $stderr != *CA* ]]
  no_change
}

@test "CF-80 from 30 days left on, up and start warn without a terminal, and go on" {
  in_project 0
  sbx up
  local old
  old=$(cat "$CA/ca.pem")
  at 70
  local cmd
  for cmd in up start; do
    sbx "$cmd"
    [ "$status" -eq 0 ]
    stderr_has_line 'sbxctr.sh: warning: the CA expires in 30 days'
    stderr_has_line "hint: $HINT"
  done
  [ "$(cat "$CA/ca.pem")" = "$old" ]
}

@test "CF-80 on a terminal, up asks; y replaces the CA and restarts the proxy, n goes on" {
  command -v script >/dev/null || skip "script not installed"
  in_project 0
  sbx up
  local old
  old=$(cat "$CA/ca.pem")
  at 71
  : >"$STUB_LOG"
  up_answer n
  [[ $output == *'The CA expires in 29 days. Replace it now? [y/N] '* ]]
  [ "$(cat "$CA/ca.pem")" = "$old" ]
  run ! grep -q '^podman restart' "$STUB_LOG"

  up_answer y
  [[ $output == *'100 days left'*'demo.proxy Restarted'* ]]
  [ "$(cat "$CA/ca.pem")" != "$old" ]
  grep -qx 'podman restart demo.proxy' "$STUB_LOG"
  # the containers stay
  no_change
}

@test "CF-80 an expired CA stops up and start before any change" {
  in_project 0
  sbx up
  at 100
  : >"$STUB_LOG"
  local cmd
  for cmd in up start; do
    sbx "$cmd"
    [ "$status" -eq 1 ]
    [[ $stderr == *'error: the CA expired on '*"hint: $HINT" ]]
  done
  no_change
}

@test "CF-80 a CA that somebody removed is made again, and the containers start again" {
  in_project 0
  sbx up
  rm -r "$CA"
  : >"$STUB_LOG"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(changes)" = $'stop demo.agent\nstop demo.proxy\nstart demo.proxy\nstart demo.agent' ]
}

@test "CF-81 exec warns from 30 days left on, and still runs the command" {
  in_project 0
  sbx up
  sbx exec true
  [ -z "$stderr" ]
  at 99
  sbx exec true
  [ "$status" -eq 0 ]
  stderr_has_line 'sbxctr.sh: warning: the CA expires in 1 day'
  at 100
  sbx exec true
  [ "$status" -eq 0 ]
  stderr_has_line 'sbxctr.sh: warning: the CA has expired, so HTTPS fails in the agent'
  # it makes none
  rm -r "$CA"
  sbx exec true
  [ -z "$stderr" ]
  [ ! -e "$CA" ]
}

@test "CF-78 config ca --replace restarts the running proxies of all projects" {
  in_project 0
  sbx up
  # other projects: a running proxy, a stopped one, and one with another CA
  local c
  for c in other old foreign; do cp -R "$STUB_LOG.ctr/c/demo.proxy" "$STUB_LOG.ctr/c/$c.proxy"; done
  rm "$STUB_LOG.ctr/c/old.proxy/running"
  printf /elsewhere/ca >"$STUB_LOG.ctr/c/foreign.proxy/label.sbxctr.ca"
  cd "$TMP/empty"
  : >"$STUB_LOG"
  sbx config ca --replace
  [ "$status" -eq 0 ]
  [ "$(grep '^podman restart' "$STUB_LOG")" = $'podman restart demo.proxy\npodman restart other.proxy' ]
  [ "$(grep -c '^hint: ' <<<"$output")" -eq 1 ]
  output_has_line 'agents Unchanged'
  output_has_line 'hint: programs that already run in an agent, such as claude, must start again'

  # the CA is new, so a Podman that fails is only a warning
  STUB_FAIL="restart" sbx config ca --replace
  [ "$status" -eq 0 ]
  stderr_has_line 'sbxctr.sh: warning: cannot restart demo.proxy; it still uses the old CA'
  STUB_FAIL="ps" sbx config ca --replace
  [ "$status" -eq 0 ]
  stderr_has_line 'sbxctr.sh: warning: cannot list the running proxies; they still use the old CA'

  # after others could open the folder, the files are new ones
  chmod 755 "$CA"
  sbx config ca --replace
  output_has_line "hint: run 'sbxctr.sh stop' and 'sbxctr.sh start' in each project that runs"
}
