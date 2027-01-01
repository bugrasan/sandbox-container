#!/usr/bin/env bats
# Tests of the proxy files that the user can set (AD-99): allowed_hosts,
# allowed_hosts_file, and squid_file in [proxy], with stubbed container tools
# shellcheck disable=SC2030,SC2031,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  cd "$DEMO" || return 1
  printf 'a.example.org\n' >hosts.txt
  printf 'acl a dstdomain "/config/allowed-hosts"\n' >my.conf
  chmod 0644 my.conf
}

teardown() {
  teardown_fixture
}

# refused <text of the error>: config validate shows it, and up ends with it
# before any change
refused() {
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ] || { echo "validate: $status $output" >&2; return 1; }
  [[ $output == *"Error $1"* ]] || { echo "validate: $output" >&2; return 1; }
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ] || { echo "up: $status" >&2; return 1; }
  [[ $stderr == *"error: $1"*$'\nhint: '* ]] || { echo "up: $stderr" >&2; return 1; }
  no_change
}

accepted() {
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ] || { echo "$output$stderr" >&2; return 1; }
}

shown() {
  run --separate-stderr "$SCRIPT" config show
  grep -Eq "^proxy\.$1 +$2 +$3\$" <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "allowed_hosts takes hosts and domains, on one or several lines" {
  write_proj '[proxy]' 'allowed_hosts = [' '  "github.com", # x' '  ".npmjs.org",' ']'
  accepted
  shown allowed_hosts 'github.com, .npmjs.org' project
}

@test "each wrong entry of allowed_hosts is named, and up changes nothing" {
  write_proj '[proxy]' 'allowed_hosts = ["ok.org", "https://a.org/", "10.0.0.1"]'
  refused "allowed_hosts in $PROJFILE: host 'https://a.org/' is a URL or has a path"
  run "$SCRIPT" config validate
  [[ $output == *"Error allowed_hosts in $PROJFILE: host '10.0.0.1' is an IP address"* ]]
  [[ $output != *"'ok.org'"* ]]
}

@test "an empty list is a value, and does not count as unset" {
  write_conf '[proxy]' 'allowed_hosts = ["user.org"]'
  shown allowed_hosts user.org user
  write_proj '[proxy]' 'allowed_hosts = []'
  accepted
  shown allowed_hosts '\[\]' project
}

@test "a wrong type of a proxy file key ends up, in both files" {
  local v
  for v in 'allowed_hosts = "github.com"' 'allowed_hosts = [1]' 'allowed_hosts_file = ["a"]' \
    'squid_file = 1.5'; do
    write_proj '[proxy]' "$v"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    stderr_has_line "sbxctr.sh: error: ${v%% *} for [proxy] in $PROJFILE cannot be used"
    no_change
    write_proj '[proxy]'
    write_conf '[proxy]' "$v"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    stderr_has_line "sbxctr.sh: error: ${v%% *} for [proxy] in $CONF cannot be used"
    no_change
    rm "$CONF"
  done
}

@test "the project wins over the user file, whichever key it uses" {
  # each user value is wrong, so it would be an error if it counted
  write_conf '[proxy]' 'allowed_hosts_file = "/nope"'
  write_proj '[proxy]' 'allowed_hosts = ["a.org"]'
  accepted
  write_conf '[proxy]' 'allowed_hosts = ["nope"]'
  write_proj '[proxy]' 'allowed_hosts_file = "hosts.txt"'
  accepted
  write_proj '[proxy]'
  refused "allowed_hosts in $CONF: host 'nope' has no domain"
}

@test "in one file, allowed_hosts_file wins with a warning" {
  write_proj '[proxy]' 'allowed_hosts = ["nope"]' 'allowed_hosts_file = "hosts.txt"'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ]
  warned "allowed_hosts in $PROJFILE has no effect, as allowed_hosts_file is set too" 'remove one of them'
}

@test "a wrong line of allowed_hosts_file is named with its number" {
  printf '# mine\n\na.org # x\nb.org:443\n' >hosts.txt
  write_proj '[proxy]' 'allowed_hosts_file = "hosts.txt"'
  refused "$DEMO/hosts.txt:4: host 'b.org:443' has a port"
}

@test "a relative path starts at the folder of its config file, and ~ is the home folder" {
  mkdir -p "${CONF%/*}" "$HOME/x"
  cp hosts.txt "${CONF%/*}/user-hosts.txt"
  cp my.conf "$HOME/x/my.conf"
  write_conf '[proxy]' 'allowed_hosts_file = "user-hosts.txt"' 'squid_file = "~/x/my.conf"'
  accepted
  shown allowed_hosts_file "${CONF%/*}/user-hosts.txt" user
  shown squid_file "$HOME/x/my.conf" user
  cd mnt-workspaces
  accepted
}

@test "a file that is missing, or that the agent can write, is refused" {
  local key
  for key in allowed_hosts_file squid_file; do
    write_proj '[proxy]' "$key = \"nope\""
    refused "$key $DEMO/nope is not a file"
    cp my.conf mnt-home/mine
    write_proj '[proxy]' "$key = \"mnt-home/mine\""
    refused "$key $DEMO/mnt-home/mine is writable by the agent"
    ln -sf mnt-home/mine link
    write_proj '[proxy]' "$key = \"link\""
    refused "$key $DEMO/link is writable by the agent"
  done
}

@test "allowed_hosts outside of its section ends up" {
  local text
  for text in $'[agent]\nallowed_hosts = []' $'allowed_hosts = []\n[agent]'; do
    write_proj "$text"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    stderr_has_line "sbxctr.sh: error: allowed_hosts for [proxy] in $PROJFILE cannot be used"
    no_change
  done
}

@test "update --rebuild finds a wrong host before it removes a container" {
  "$SCRIPT" up
  write_proj '[proxy]' 'allowed_hosts = ["https://a.org"]'
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" update --rebuild --yes
  [ "$status" -eq 1 ]
  [[ $stderr == *"host 'https://a.org' is a URL or has a path"* ]]
  no_change
}

@test "a squid_file that never reads the allowed hosts gives a warning when there are some" {
  printf '# "/config/allowed-hosts"\nhttp_access allow all\n' >my.conf
  write_proj '[proxy]' 'squid_file = "my.conf"'
  run --separate-stderr "$SCRIPT" up
  [[ "$status" -eq 0 && $stderr != *"have no effect"* ]]
  write_proj '[proxy]' 'squid_file = "my.conf"' 'allowed_hosts = ["a.org"]'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ]
  [[ $stderr == *"warning: squid_file $DEMO/my.conf does not read /config/allowed-hosts, so your allowed hosts have no effect"* ]]
}

@test "allowed_hosts_file cannot be the file that sbxctr writes" {
  printf 'a.org\n' >sbx-local/allowed-hosts
  write_proj '[proxy]' 'allowed_hosts_file = "sbx-local/allowed-hosts"'
  refused "allowed_hosts_file $DEMO/sbx-local/allowed-hosts is a file that sbxctr writes for Squid"
}

@test "AD-104 the generated files show hosts of common tools, and the list works once it is active" {
  local scope
  for scope in user project; do
    run "$SCRIPT" config gen --$scope --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *$'\n#allowed_hosts = [\n#  # VS Code extensions\n#  "marketplace.visualstudio.com",\n'*$'#  "registry.npmjs.org",\n#]\n'* ]]
    output_has_line '#squid_file = ""'
  done
  run "$SCRIPT" config gen --project --dry-run
  sed '/^#allowed_hosts = \[$/,/^#\]$/s/^#//' <<<"$output" >"$PROJFILE"
  accepted
  shown allowed_hosts 'marketplace.visualstudio.com, .*, registry.npmjs.org' project
}

# The mounts of the proxy, without that of the CA
proxy_mounts() {
  created_opt proxy mount | grep -v target=/ca/
}

hosts_mount() {
  echo "type=bind,source=$DEMO/sbx-local/allowed-hosts,target=/config/allowed-hosts,ro"
}

@test "AD-104 without the keys, no host is open, whatever the image says" {
  run "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(proxy_mounts)" = "$(hosts_mount)" ]
  run ! grep -v '^#' sbx-local/allowed-hosts
  created_opt proxy tmpfs | grep -qx '/tmp/log:size=16m'
}

@test "up writes the hosts for Squid, and a changed host makes only the proxy new" {
  write_proj '[proxy]' 'allowed_hosts = ["A.org", ".a.org", "b.org"]'
  (umask 077; "$SCRIPT" up)
  # Squid stops on a host that another entry covers
  [ "$(grep -v '^#' sbx-local/allowed-hosts)" = $'.a.org\nb.org' ]
  [ "$(stat -c %a sbx-local/allowed-hosts 2>/dev/null || stat -f %Lp sbx-local/allowed-hosts)" = 644 ]
  [ "$(proxy_mounts)" = "$(hosts_mount)" ]
  : >"$STUB_LOG"
  "$SCRIPT" up
  no_change
  write_proj '[proxy]' 'allowed_hosts = [".a.org"]'
  : >"$STUB_LOG"
  "$SCRIPT" up
  [ "$(grep -v '^#' sbx-local/allowed-hosts)" = .a.org ]
  # Squid reads the new file first, before any container changes
  assert_order '^podman run .*source=.*/allowed-hosts.new,target=/config/allowed-hosts,ro .* squid -k parse' \
    '^podman create --name=demo.proxy.new '
  log_lacks 'podman stop demo.agent'
  write_proj '[proxy]'
  "$SCRIPT" up
  run ! grep -v '^#' sbx-local/allowed-hosts
}

@test "an empty list gives Squid a file without a host" {
  write_proj '[proxy]' 'allowed_hosts = []'
  "$SCRIPT" up
  run ! grep -v '^#' sbx-local/allowed-hosts
  proxy_mounts | grep -q target=/config/allowed-hosts
}

@test "up mounts squid_file, and a change inside the file makes the proxy new" {
  write_proj '[proxy]' 'squid_file = "my.conf"'
  "$SCRIPT" up
  [ "$(proxy_mounts | grep -v allowed-hosts)" = "type=bind,source=$DEMO/sbx-local/squid-in-use.conf,target=/config/squid.conf,ro" ]
  cmp my.conf sbx-local/squid-in-use.conf
  : >"$STUB_LOG"
  "$SCRIPT" up
  no_change
  echo '# more' >>my.conf
  "$SCRIPT" up
  grep -q '^podman create --name=demo.proxy.new ' "$STUB_LOG"
}

@test "an edit of squid_file waits for the next up, and other files on the disk make the proxy new" {
  chmod 0600 my.conf
  write_proj '[proxy]' 'squid_file = "my.conf"'
  "$SCRIPT" up
  echo '# more' >>my.conf
  "$SCRIPT" stop
  "$SCRIPT" start
  run ! grep -q more sbx-local/squid-in-use.conf
  # the settings are the same, but a restart may have read this
  echo '# other' >sbx-local/squid-in-use.conf
  sed -i '$d' my.conf
  : >"$STUB_LOG"
  "$SCRIPT" up
  grep -q '^podman create --name=demo.proxy.new ' "$STUB_LOG"
  cmp my.conf sbx-local/squid-in-use.conf
}

@test "files that Squid refuses change neither the proxy nor its hosts" {
  local before cmd
  write_proj '[proxy]' 'allowed_hosts = ["a.org"]' 'squid_file = "my.conf"'
  "$SCRIPT" up
  before=$(cat sbx-local/allowed-hosts)
  write_proj '[proxy]' 'allowed_hosts = ["b.org"]' 'squid_file = "my.conf"'
  for cmd in up proxy-restart; do
    : >"$STUB_LOG"
    STUB_PARSE_RC=1 run --separate-stderr "$SCRIPT" "$cmd"
    [ "$status" -eq 1 ]
    assert_error_hint "Squid cannot use squid_file $DEMO/my.conf; the proxy is not changed" \
      'correct what the lines above name'
    no_change
    [ "$(cat sbx-local/allowed-hosts)" = "$before" ]
    [ ! -e sbx-local/allowed-hosts.new ]
  done
}

@test "proxy-restart takes new hosts too" {
  "$SCRIPT" up
  write_proj '[proxy]' 'allowed_hosts = ["b.org"]'
  "$SCRIPT" proxy-restart
  proxy_mounts | grep -q target=/config/allowed-hosts
  grep -qx b.org sbx-local/allowed-hosts
}
