#!/usr/bin/env bash
# Installs the tools of one gh-test cell on its runner (Linux or macOS).
# Usage: gh-test-install.sh <podman|docker|none>
# Env: GH_TEST_DEPS_FILE is the PR's dependency manifest (tests/deps.tsv)
set -euo pipefail

runtime=${1:-}
case $runtime in
  podman | docker | none) ;;
  *) echo "usage: gh-test-install.sh <podman|docker|none>" >&2; exit 2 ;;
esac

# No token reaches Homebrew or the hooks of apt
unset GH_TOKEN GITHUB_TOKEN

os=$(uname -s)
arch=$(uname -m)
versions=${RUNNER_TEMP:-/tmp}/gh-test-versions.txt
brew_bin=""
script_dir=$(cd "$(dirname "$0")" && pwd)
deps_file=${GH_TEST_DEPS_FILE:-}

# Extra apt or brew packages the PR declares; the manifest is data only
extra_deps() {
  [[ -n $deps_file ]] || return 0
  "$script_dir/gh-test-deps.sh" "$deps_file" "$1"
}

# Puts a folder first on PATH now and for later workflow steps
path_first() {
  PATH=$1:$PATH
  export PATH
  if [[ -n ${GITHUB_PATH:-} ]]; then echo "$1" >>"$GITHUB_PATH"; fi
}

# Finds the Homebrew prefix and puts its bin folder first on PATH
find_brew() {
  local p
  for p in /home/linuxbrew/.linuxbrew /opt/homebrew /usr/local; do
    if [[ -x $p/bin/brew ]]; then
      brew_bin=$p/bin
      path_first "$brew_bin"
      return 0
    fi
  done
  return 1
}

# Puts the GNU tools and openssl@3 first on PATH on macOS (sbxctr.sh, broker)
use_gnu_tools() {
  local prefix tool dir
  prefix=$(brew --prefix)
  # gnu-getopt is keg-only: its bin folder holds the util-linux getopt
  dir=$(brew --prefix gnu-getopt)/bin
  if [[ ! -x $dir/getopt ]]; then
    echo "getopt missing: $dir/getopt (gnu-getopt not installed?)" >&2
    return 1
  fi
  path_first "$dir"
  # openssl@3 is keg-only; brew_bin may hold a different openssl
  dir=$(brew --prefix openssl@3)/bin
  if [[ ! -x $dir/openssl ]]; then
    echo "openssl missing: $dir/openssl (openssl@3 not installed?)" >&2
    return 1
  fi
  path_first "$dir"
  for tool in coreutils findutils gnu-sed; do
    dir=$prefix/opt/$tool/libexec/gnubin
    if [[ ! -d $dir ]]; then
      echo "gnubin folder missing: $dir ($tool not installed?)" >&2
      return 1
    fi
    path_first "$dir"
  done
}

# Installs Homebrew on Linux when it is missing, then the latest podman
install_podman_linux() {
  if ! find_brew; then
    NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL \
      https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    find_brew || { echo "Homebrew not found after install" >&2; return 1; }
  fi
  brew install podman
}

# gVisor for tests/live/isolation.bats; only on amd64, the other cells are exempt
# there (docs/spec-gh-test.md, G4)
install_runsc() {
  local version=20261230.0 dir
  local sum=6cf891ee9207a05b1ee5807924c2d61b78f55f5379fb21f73480da0a39d07bb0b32ae2236e2e918fdaf8d97411452934fe79bd4a0875c57fe8b75494d2f6e1d0
  [[ $arch == x86_64 ]] || return 0
  dir=$(mktemp -d)
  curl -fsSL --retry 3 -o "$dir/gvisor.tar.bz2" \
    "https://storage.googleapis.com/gvisor/releases/release/$version/$arch/gvisor.tar.bz2"
  echo "$sum  $dir/gvisor.tar.bz2" | sha512sum --check --quiet
  tar -xjf "$dir/gvisor.tar.bz2" -C "$dir" runsc gvisor-bin
  sudo install -m 0755 "$dir/runsc" /usr/local/bin/runsc
  sudo install -d -m 0755 /usr/local/bin/gvisor-bin
  sudo install -m 0755 "$dir"/gvisor-bin/* /usr/local/bin/gvisor-bin/
  rm -rf "$dir"
  runsc --version
}

# Some runners send the names of GitHub to a proxy on the loopback address, which
# a container cannot reach (#107, actions/runner-images#15583). This takes the
# resolver of systemd then, as on the other runners
use_public_dns() {
  local name=api.github.com address
  [[ $(getent ahostsv4 "$name") == 127.* ]] || return 0
  echo "gh-test-install: $name is a loopback address here; using the resolver of systemd"
  sudo ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  address=$(getent ahostsv4 "$name") || address=""
  if [[ -z $address || $address == 127.* ]]; then
    echo "$name still has no address that a container can reach (#107)" >&2
    return 1
  fi
}

# Rootless podman: user namespaces, subuid/subgid, config, systemd units
setup_podman_rootless() {
  local user uid cfg unit conf sock
  user=$(id -un)
  uid=$(id -u)
  cfg=$HOME/.config/containers
  unit=$HOME/.config/systemd/user

  if [[ -e /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]]; then
    sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
  fi
  grep -q "^$user:" /etc/subuid ||
    echo "$user:100000:65536" | sudo tee -a /etc/subuid >/dev/null
  grep -q "^$user:" /etc/subgid ||
    echo "$user:100000:65536" | sudo tee -a /etc/subgid >/dev/null

  if [[ -z ${XDG_RUNTIME_DIR:-} ]]; then
    XDG_RUNTIME_DIR=/run/user/$uid
    export XDG_RUNTIME_DIR
    if [[ -n ${GITHUB_ENV:-} ]]; then
      echo "XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR" >>"$GITHUB_ENV"
    fi
  fi

  mkdir -p "$cfg" "$unit"
  [[ -e $cfg/policy.json ]] ||
    printf '%s\n' '{"default":[{"type":"insecureAcceptAnything"}]}' \
      >"$cfg/policy.json"
  [[ -e $cfg/registries.conf ]] ||
    printf '%s\n' 'unqualified-search-registries = ["docker.io"]' \
      >"$cfg/registries.conf"

  # Homebrew podman defaults to rootful storage paths; force rootless ones
  printf '%s\n' '[storage]' 'driver = "overlay"' \
    "graphroot = \"$HOME/.local/share/containers/storage\"" \
    "runroot = \"$XDG_RUNTIME_DIR/containers\"" >"$cfg/storage.conf"
  # A dedicated override file always wins over any existing containers.conf
  conf=$cfg/gh-test.conf
  printf '%s\n' '[engine]' \
    "static_dir = \"$HOME/.local/share/containers/storage/libpod\"" \
    "tmp_dir = \"$XDG_RUNTIME_DIR/libpod/tmp\"" '' '[network]' \
    'firewall_driver = "nftables"' >"$conf"
  export CONTAINERS_CONF_OVERRIDE=$conf
  if [[ -n ${GITHUB_ENV:-} ]]; then
    echo "CONTAINERS_CONF_OVERRIDE=$conf" >>"$GITHUB_ENV"
  fi

  printf '%s\n' '[Socket]' 'ListenStream=%t/podman/podman.sock' \
    'SocketMode=0600' '' '[Install]' 'WantedBy=sockets.target' \
    >"$unit/podman.socket"
  printf '%s\n' '[Unit]' 'Description=Podman API service' '' '[Service]' \
    'Type=exec' "Environment=PATH=$brew_bin:/usr/local/bin:/usr/bin:/bin" \
    "Environment=CONTAINERS_CONF_OVERRIDE=$conf" \
    "ExecStart=$brew_bin/podman system service --time=0" \
    >"$unit/podman.service"

  # Lingering gives the runner user a systemd user manager and /run/user
  sudo loginctl enable-linger "$user"
  systemctl --user daemon-reload || true

  # The Homebrew podman must win over any distro podman
  if [[ $(command -v podman) != "$brew_bin/podman" ]]; then
    echo "podman does not resolve to $brew_bin/podman" >&2
    return 1
  fi
  use_public_dns
  podman --version
  podman info >/dev/null
  # Diagnostics only; errors are ignored
  podman info --format \
    '{{.Host.NetworkBackend}} {{.Host.NetworkBackendInfo.Version}}' || true
  podman info --format '{{.Host.NetworkBackendInfo.Driver}}' || true
  grep -H firewall_driver "$conf" || true

  # Smoke check: a bridge network through the API socket (netavark path)
  sock=unix://$XDG_RUNTIME_DIR/podman/podman.sock
  if ! systemctl --user start podman.socket; then
    echo "cannot start the podman.socket user unit" >&2
    return 1
  fi
  if ! podman --url "$sock" network create gh-test-smoke; then
    echo "podman cannot create a network through the API socket" >&2
    return 1
  fi
  if ! podman --url "$sock" run --rm --network gh-test-smoke \
    docker.io/library/busybox true; then
    podman --url "$sock" network rm -f gh-test-smoke || true
    echo "podman cannot run a container on a bridge network (API socket)" >&2
    return 1
  fi
  podman --url "$sock" network rm -f gh-test-smoke
}

# Docker CE from Docker's apt repository
install_docker_linux() {
  local codename pkgs
  # dpkg-query exits 1 when no moby package exists; that is fine
  pkgs=$(dpkg-query -W -f '${Package} ${Status}\n' 'moby-*' 2>/dev/null |
    awk '$NF == "installed" {print $1}' || true)
  if [[ -n $pkgs ]]; then
    # shellcheck disable=SC2086
    sudo apt-get remove -y $pkgs
  fi
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  # shellcheck disable=SC1091
  codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
  echo "deb [arch=$(dpkg --print-architecture)" \
    "signed-by=/etc/apt/keyrings/docker.asc]" \
    "https://download.docker.com/linux/ubuntu $codename stable" |
    sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io \
    docker-buildx-plugin docker-compose-plugin
  sudo systemctl enable --now docker
  sudo usermod -aG docker "$(id -un)"
  sudo docker info >/dev/null
}

# The bash the tests use: the Homebrew one on macOS, where this runs in 3.2
bash_version() {
  if [[ $os == Darwin && -x $brew_bin/bash ]]; then
    "$brew_bin/bash" --version | awk 'NR == 1 {print $4}'
  else
    echo "$BASH_VERSION"
  fi
}

# Fails when a tool the tests need is not on PATH
check_tools() {
  local tool rc=0
  for tool in bats parallel timeout age socat jq openssl python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      echo "required tool missing: $tool" >&2
      rc=1
    fi
  done
  return "$rc"
}

# One "name: version" line per tool; unknown when a tool is missing
write_versions() {
  local v
  {
    echo "os: $(uname -sr)"
    echo "arch: $arch"
    echo "bash: $(bash_version)"
    if [[ $os == Darwin ]]; then
      echo "sed: $(sed --version | head -1)"
      # shellcheck disable=SC2185
      echo "find: $(find --version | head -1)"
      echo "realpath: $(realpath --version | head -1)"
      echo "getopt: $(getopt --version)"
    fi
    echo "git: $(git --version | awk '{print $3}')"
    v=$(bats --version 2>/dev/null | awk '{print $2}') || true
    echo "bats: ${v:-unknown}"
    v=$(parallel --version 2>/dev/null | awk 'NR == 1 {print $3}') || true
    echo "parallel: ${v:-unknown}"
    if [[ $os == Linux ]]; then
      # Which coreutils provide timeout: GNU or uutils (Ubuntu 26.04 default)
      v=$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' \
        'coreutils-from-*' 2>/dev/null | awk '$1 == "ii" {print $2}' |
        paste -sd, -) || true
      echo "coreutils: ${v:-unknown}"
      v=$(timeout --version 2>/dev/null | head -1) || true
      echo "timeout: ${v:-unknown}"
      v=$(readlink -f "$(command -v timeout)" 2>/dev/null) || true
      echo "timeout-path: ${v:-unknown}"
    fi
    if command -v podman >/dev/null 2>&1; then
      echo "podman: $(podman --version | awk '{print $3}')"
    fi
    if [[ $runtime == docker ]]; then
      v=$(sudo docker --version 2>/dev/null | awk '{print $3}' | tr -d ,) ||
        true
      echo "docker: ${v:-unknown}"
    fi
  } >"$versions"
}

install_all() {
  local extra p
  local -a pkgs=()
  if [[ $os == Darwin ]]; then
    # An invalid manifest fails the install before anything is installed
    extra=$(extra_deps brew)
    find_brew || { echo "Homebrew not found" >&2; return 1; }
    brew install bash coreutils findutils gnu-sed gnu-getopt bats-core \
      parallel age socat jq openssl@3 python3
    if [[ -n $extra ]]; then
      while IFS= read -r p; do pkgs+=("$p"); done <<<"$extra"
      brew install "${pkgs[@]}"
    fi
    path_first "$brew_bin"
    use_gnu_tools
    return 0
  fi
  extra=$(extra_deps apt)
  sudo apt-get update
  # GNU coreutils: uutils 0.10.0 timeout 0 does not forward TERM (BUG-01)
  sudo apt-get install -y coreutils-from-gnu coreutils-from-uutils- \
    --allow-remove-essential
  sudo apt-get install -y bats parallel uidmap age zsh nftables socat jq \
    openssl python3
  if [[ -n $extra ]]; then
    while IFS= read -r p; do pkgs+=("$p"); done <<<"$extra"
    sudo apt-get install -y "${pkgs[@]}"
  fi
  case $runtime in
    podman)
      sudo apt-get install -y bzip2
      install_runsc
      install_podman_linux && setup_podman_rootless ;;
    docker) install_docker_linux ;;
    *) ;;
  esac
}

# Runs in a child so that set -e stays active inside install_all
if [[ ${2:-} == --do ]]; then
  set -E
  trap 'echo "gh-test-install: failed at line $LINENO: $BASH_COMMAND" >&2' ERR
  install_all
  exit 0
fi
rc=0
"$BASH" "$0" "$runtime" --do || rc=$?
# Homebrew is on PATH only for macOS and podman cells
if [[ $os == Darwin || $runtime == podman ]]; then find_brew || true; fi
if [[ $os == Darwin && $rc -eq 0 ]]; then use_gnu_tools || true; fi
if [[ $rc -eq 0 ]]; then check_tools || rc=1; fi
write_versions || true
cat "$versions"
exit "$rc"
