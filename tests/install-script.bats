#!/usr/bin/env bats
# Tests of install.sh with stubs of curl and uname: no network, and nothing is
# installed. Run: bats tests/install-script.bats
# shellcheck disable=SC2016,SC2154

bats_require_minimum_version 1.5.0

setup() {
  T=$BATS_TEST_TMPDIR
  SCRIPT=$BATS_TEST_DIRNAME/../install.sh
  mkdir -p "$T/bin" "$T/web" "$T/tmp"
  export TMPDIR=$T/tmp WEB=$T/web CALLS=$T/calls OS=Linux ARCH=x86_64
  # curl ... -o <file> ... <url>: serves the files of $WEB, with / as _
  cat >"$T/bin/curl" <<'EOF'
#!/bin/sh
while [ $# -gt 1 ]; do [ "$1" != -o ] || out=$2; shift; done
url=${1#https://github.com/bugrasan/sandbox-container/}
echo "$url" >>"$CALLS"
file=$WEB/$(echo "$url" | tr / _)
[ ! -e "$file.down" ] || exit 7
if [ -e "$file" ]; then cp "$file" "$out"; printf 200; else echo no >"$out"; printf 404; fi
EOF
  printf '#!/bin/sh\n[ "$1" = -s ] && echo "$OS" || echo "$ARCH"\n' >"$T/bin/uname"
  printf '#!/bin/sh\necho "$ARM"\n' >"$T/bin/sysctl"
  chmod +x "$T/bin/"*
  PATH=$T/bin:$PATH
}

# serve <path of the release> <file>: a program that prints its name and words, and
# its line in SHA256SUMS
serve() {
  local name=releases_$1_$2
  printf '#!/bin/sh\nprintf "%%s|" ran "$@"\necho\ncat\n' >"$WEB/$name"
  (cd "$WEB" && openssl dgst -sha256 -r "$name") | sed "s/ .*/  $2/" >>"$WEB/releases_$1_SHA256SUMS"
}

@test "install.sh takes the latest release, and checks it" {
  serve latest_download sbxctr-x86_64-unknown-linux-musl
  run -0 --separate-stderr sh "$SCRIPT" </dev/null
  [ "$output" = 'ran|install|' ]
  [[ $stderr == *'sbxctr-x86_64-unknown-linux-musl Checked with SHA256SUMS'* ]]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "install.sh from a pipe gives the options to install, not its own text" {
  serve latest_download sbxctr-x86_64-unknown-linux-musl
  run -0 --separate-stderr sh -s -- --aliases 'sb, s' --install-dir "a 'b" --no-completion <"$SCRIPT"
  [ "$output" = "ran|install|--aliases|sb, s|--install-dir|a 'b|--no-completion|" ]
}

@test "install.sh --dev takes the newest release, and adds --force once" {
  printf '<link href="https://github.com/x/releases/tag/2.0.0-dev.3"/>\n<link href="https://github.com/x/releases/tag/1.0.0"/>\n' >"$WEB/releases.atom"
  serve download_2.0.0-dev.3 sbxctr-x86_64-unknown-linux-musl
  run -0 --separate-stderr sh "$SCRIPT" --aliases sb --dev
  [ "$output" = 'ran|install|--aliases|sb|--force|' ]
  run -0 --separate-stderr sh "$SCRIPT" --force --release 2.0.0-dev.3
  [ "$output" = 'ran|install|--force|' ]
  # the feed also lists tags without a release
  printf '<link href="https://github.com/x/releases/tag/%s"/>\n' backup%2Fx v6 2.0.0-dev.4 2.0.0-dev.3 1.0.0 >"$WEB/releases.atom"
  run -0 --separate-stderr sh "$SCRIPT" --dev
  [[ $output == 'ran|install|--force|' && $stderr == *'Downloading 2.0.0-dev.3'* ]]
  : >"$WEB/releases_download_2.0.0-dev.4_SHA256SUMS.down"
  run -1 sh "$SCRIPT" --dev
  [[ $output == *'cannot download the checksums of 2.0.0-dev.4'* && $output != *'ran|'* ]]
  # a release after the dev version is the newest
  printf '<link href="https://github.com/x/releases/tag/3.0.0"/>\n' >"$WEB/releases.atom"
  serve download_3.0.0 sbxctr-x86_64-unknown-linux-musl
  run -0 --separate-stderr sh "$SCRIPT" --dev
  [ "$output" = 'ran|install|' ]
}

@test "install.sh takes the file of this computer" {
  local os arch arm file
  while read -r os arch arm file; do
    rm -f "$WEB/releases_latest_download_SHA256SUMS"
    serve latest_download "$file"
    OS=$os ARCH=$arch ARM=$arm run -0 --separate-stderr sh "$SCRIPT"
    [[ $stderr == *"$file Checked"* ]] || { echo "$os $arch: $stderr" >&2; return 1; }
  done <<'EOF'
Linux aarch64 0 sbxctr-aarch64-unknown-linux-musl
Darwin arm64 1 sbxctr-aarch64-apple-darwin
Darwin x86_64 1 sbxctr-aarch64-apple-darwin
EOF
  : >"$CALLS"
  OS=FreeBSD ARCH=amd64 run -1 sh "$SCRIPT"
  [[ $output == *'there is no release for FreeBSD on amd64'* ]]
  [ ! -s "$CALLS" ]
}

@test "install.sh runs nothing when the checksum is wrong, missing, or not there" {
  local f=sbxctr-x86_64-unknown-linux-musl
  serve latest_download "$f"
  echo changed >>"$WEB/releases_latest_download_$f"
  run -1 sh "$SCRIPT"
  [[ $output == *"the checksum of $f is wrong"* && $output != *'ran|'* ]]
  echo 'abc  other' >"$WEB/releases_latest_download_SHA256SUMS"
  run -1 sh "$SCRIPT"
  [[ $output == *"SHA256SUMS has no line for $f"* && $output != *'ran|'* ]]
  rm "$WEB/releases_latest_download_SHA256SUMS"
  run -1 sh "$SCRIPT"
  [[ $output == *'cannot download the checksums'* && $output != *'ran|'* ]]
  : >"$WEB/releases_latest_download_SHA256SUMS.down"
  run -1 sh "$SCRIPT"
  [[ $output == *'cannot download the checksums'* && $output != *'ran|'* ]]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "install.sh installs the Bash script of v8 with a warning, as it has no checksums" {
  serve download_v8 sbxctr.sh
  rm "$WEB/releases_download_v8_SHA256SUMS"
  run -0 --separate-stderr sh "$SCRIPT" --release=v8
  [ "$output" = 'ran|install|' ]
  [[ $stderr == *'warning: v8 has no SHA256SUMS'* ]]
  # a failed download of the checksums is no release without them
  : >"$WEB/releases_download_v8_SHA256SUMS.down"
  run -1 sh "$SCRIPT" --release v8
  [[ $output != *'ran|'* ]]
}

@test "install.sh refuses wrong options and unknown releases" {
  run -1 sh "$SCRIPT" --release
  [[ $output == *'--release needs a tag'* ]]
  run -1 sh "$SCRIPT" --dev --release v8
  [[ $output == *'exclude each other'* ]]
  run -1 sh "$SCRIPT" --release ../../evil
  [[ $output == *'is not a tag of a release'* ]]
  run -1 sh "$SCRIPT" --release 9.9.9
  [[ $output == *'there is no sbxctr-x86_64-unknown-linux-musl in 9.9.9'* ]]
  run -0 sh "$SCRIPT" --help
  [[ $output == *'Usage: install.sh'* ]]
}
