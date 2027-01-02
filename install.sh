#!/bin/sh
# Downloads a release of sbxctr, checks it, and runs its command "install":
#
#   curl -fsSL https://raw.githubusercontent.com/bugrasan/sandbox-container/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/bugrasan/sandbox-container/main/install.sh | sh -s -- --dev --aliases sb
#
# Everything is in functions, so that a download that ends early runs nothing.
set -eu

REPO=https://github.com/bugrasan/sandbox-container

usage() {
  cat <<'EOF'
Usage: install.sh [--dev | --release <tag>] [options of 'sbxctr install']

Download a release of sbxctr, check it with SHA256SUMS, and install it.

Options:
  --dev             the newest release, also when it is a dev version
  --release <tag>   this release, for example 10.0.0, 11.0.0-dev.1, or v8
  -h, --help        show this help

Without --dev and --release, it takes the latest release that is no dev version.
All other options go to 'sbxctr install', for example:
  --install-dir <dir>   target folder
  --aliases <list>      extra command names, comma-separated
  --no-completion       install no shell completion
  --force               replace existing files; always set for a dev version
EOF
}

say() { printf '%s\n' "$*" >&2; }
fail() {
  say "install.sh: error: $1"
  [ $# -lt 2 ] || say "hint: $2"
  exit 1
}
has() { command -v "$1" >/dev/null 2>&1; }

# fetch <url> <file>: 0 when it is there, 44 when the server does not have it, and
# 1 for every other failure
fetch() {
  if has curl; then
    code=$(curl -sSL --proto '=https' --tlsv1.2 --retry 2 -o "$2" -w '%{http_code}' "$1") || return 1
    case $code in
      200) return 0 ;;
      404) return 44 ;;
      *) say "the server answers $code for $1"; return 1 ;;
    esac
  elif has wget; then
    # 8: the server sent an error, such as 404
    wget -q --https-only -O "$2" "$1" && return 0
    [ $? -eq 8 ] || return 1
    wget --https-only --spider -S "$1" 2>&1 | grep -q '^ *HTTP/[0-9.]* 404' && return 44
    return 1
  else
    fail 'neither curl nor wget is installed' 'install one of them'
  fi
}

# The target triple of this computer, as in the names of the files
target() {
  os=$(uname -s) arch=$(uname -m)
  # a shell under Rosetta says x86_64 on Apple silicon
  if [ "$os" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then arch=arm64; fi
  case $os/$arch in
    Linux/x86_64 | Linux/amd64) echo x86_64-unknown-linux-musl ;;
    Linux/aarch64 | Linux/arm64) echo aarch64-unknown-linux-musl ;;
    Darwin/arm64) echo aarch64-apple-darwin ;;
    *) fail "there is no release for $os on $arch" 'supported: Linux on x86-64 and arm64, macOS on Apple silicon' ;;
  esac
}

# The SHA-256 of file $1
sha256() {
  if has sha256sum; then sha256sum "$1" | cut -d' ' -f1
  elif has shasum; then shasum -a 256 "$1" | cut -d' ' -f1
  elif has openssl; then openssl dgst -sha256 -r "$1" | cut -d' ' -f1
  else fail 'sha256sum, shasum, or openssl is needed to check the download'; fi
}

# check <folder> <file>: against the line of the file in SHA256SUMS
check() {
  want=$(awk -v f="$2" '$2 == f || $2 == "*" f { print $1 }' "$1/SHA256SUMS")
  [ -n "$want" ] || fail "SHA256SUMS has no line for $2" 'do not use this release'
  got=$(sha256 "$1/$2")
  [ "$got" = "$want" ] || fail "the checksum of $2 is wrong: $got, not $want" 'try again; if it stays, do not use the file'
  say "$2 Checked with SHA256SUMS"
}

# The tag of the newest release, with dev versions. The feed has no request limit,
# unlike the API, but it also lists tags without a release, so look for the files
newest() {
  fetch "$REPO/releases.atom" "$1/feed" || fail 'cannot read the list of the releases' 'name one with --release <tag>'
  # shellcheck disable=SC2013 # a tag has no blanks
  for tag in $(grep -o 'releases/tag/[^"]*' "$1/feed" | sed 's|.*/||' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+(-dev\.[0-9]+)?$'); do
    rc=0
    fetch "$REPO/releases/download/$tag/SHA256SUMS" "$1/SHA256SUMS" || rc=$?
    case $rc in
      0) echo "$tag"; return ;;
      44) ;;
      *) fail "cannot download the checksums of $tag" 'nothing was installed; try again' ;;
    esac
  done
  fail 'the list of the releases has none with files' 'name one with --release <tag>'
}

main() {
  dev=no tag='' force=no
  # the other options stay in "$@", in their order
  n=$#
  while [ "$n" -gt 0 ]; do
    a=$1
    shift
    n=$((n - 1))
    case $a in
      --dev) dev=yes ;;
      --release=*) tag=${a#*=}; [ -n "$tag" ] || fail '--release needs a tag' ;;
      --release)
        if [ "$n" -eq 0 ] || [ -z "$1" ]; then fail '--release needs a tag' 'for example --release 10.0.0'; fi
        tag=$1
        shift
        n=$((n - 1))
        ;;
      -h | --help) usage; return 0 ;;
      *)
        [ "$a" != --force ] || force=yes
        set -- "$@" "$a"
        ;;
    esac
  done
  [ "$dev" = no ] || [ -z "$tag" ] || fail '--dev and --release exclude each other'
  case $tag in *[!A-Za-z0-9._-]*) fail "'$tag' is not a tag of a release" ;; esac

  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' EXIT
  trap 'exit 1' HUP INT TERM
  [ "$dev" = no ] || tag=$(newest "$dir")

  from=$REPO/releases/latest/download
  [ -z "$tag" ] || from=$REPO/releases/download/$tag
  # the releases until v8 are a Bash script, without checksums
  case $tag in
    v[0-9]*) file=sbxctr.sh ;;
    *) file=sbxctr-$(target) ;;
  esac
  say "$file Downloading ${tag:-the latest release}"
  rc=0
  fetch "$from/$file" "$dir/$file" || rc=$?
  [ "$rc" -ne 44 ] || fail "there is no $file in ${tag:-the latest release}" "see $REPO/releases"
  [ "$rc" -eq 0 ] || fail "cannot download $from/$file"
  rc=0
  fetch "$from/SHA256SUMS" "$dir/SHA256SUMS" || rc=$?
  if [ "$rc" -eq 0 ]; then check "$dir" "$file"
  elif [ "$rc" -eq 44 ] && [ "$file" = sbxctr.sh ]; then say "install.sh: warning: $tag has no SHA256SUMS; $file is not checked"
  else fail "cannot download the checksums of ${tag:-the latest release}" 'nothing was installed; try again'; fi

  chmod +x "$dir/$file"
  # a dev version installs itself only with --force
  case $tag in *-*) [ "$force" = yes ] || set -- "$@" --force ;; esac
  # not the rest of this script as its input
  "$dir/$file" install "$@" </dev/null
}

main "$@"
