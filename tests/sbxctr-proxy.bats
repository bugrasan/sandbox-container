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
    stderr_has_line "sbxctr: error: ${v%% *} for [proxy] in $PROJFILE cannot be used"
    no_change
    write_proj '[proxy]'
    write_conf '[proxy]' "$v"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    stderr_has_line "sbxctr: error: ${v%% *} for [proxy] in $CONF cannot be used"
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
    stderr_has_line "sbxctr: error: allowed_hosts for [proxy] in $PROJFILE cannot be used"
    no_change
  done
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

# --- the walls of the containers (IV-01, LY-05, AD-97) ---

@test "IV-01 up gives both containers no rights, and the agent only its own network" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local r
  for r in agent proxy; do
    [ "$(created_opt $r cap-drop)" = all ]
    [ "$(created_opt $r security-opt)" = no-new-privileges ]
    [ "$(created_opt $r http-proxy)" = false ]
    ! created $r | grep -Eq '^--(cap-add|privileged|device|pid|ipc|publish)' || { created $r >&2; return 1; }
  done
  [ "$(created_opt agent network)" = demo.agent:ip=10.89.0.3 ]
  [ "$(created_opt agent user)" = 1000:1000 ]
  [ "$(created_opt agent userns)" = keep-id:uid=1000,gid=1000 ]
  [ "$(created_opt proxy network)" = $'demo.proxy\ndemo.agent:ip=10.89.0.2,mac=02:42:0a:59:00:02' ]
  [ "$(created_opt proxy user)" = 13:13 ]
  # the proxy is no user of the host: a way out of it gives nothing
  [ "$(created_opt proxy userns)" = host ]
  created proxy | grep -qx -- --read-only
  created proxy | grep -qx -- --read-only-tmpfs=false
  [ "$(created_opt proxy tmpfs | tr '\n' ' ')" = '/tmp /tmp/log:size=16m /dev/shm:size=64m ' ]
}

@test "IV-01 LY-05 the containers mount only their folders" {
  mkdir -p mnt-home/.claude mnt-home/.config/gh
  set_mounts .claude .config/gh:/home/vscode/.config/gh:ro,Z
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent mount)" = "type=bind,source=$DEMO/mnt-workspaces,target=/workspaces
type=bind,source=$XDG_CONFIG_HOME/sbxctr/ca/ca.pem,target=/etc/ssl/certs/ca-certificates.crt,ro
type=bind,source=$DEMO/mnt-home/.claude,target=/home/vscode/.claude
type=bind,source=$DEMO/mnt-home/.config/gh,target=/home/vscode/.config/gh,ro,relabel=private" ]
  [ "$(created_opt proxy mount | sort)" = "type=bind,source=$DEMO/sbx-local/allowed-hosts,target=/config/allowed-hosts,ro
type=bind,source=$XDG_CONFIG_HOME/sbxctr/ca/ca-key.pem,target=/ca/ca-key.pem,ro" ]
}

@test "IV-01 a container that Podman makes with other walls is removed and never starts" {
  local row filter want role
  for row in 'agent|.[0].EffectiveCaps = ["CAP_KILL"]|it has the capabilities CAP_KILL' \
    'agent|.[0].BoundingCaps = ["CAP_CHOWN"]|it has the capabilities CAP_CHOWN' \
    'agent|.[0].HostConfig.SecurityOpt = []|it can gain privileges' \
    'agent|.[0].HostConfig.Privileged = true|it is privileged' \
    'agent|.[0].HostConfig.NetworkMode = "host"|its network mode is host' \
    'agent|.[0].NetworkSettings.Networks.podman = {}|its networks are '"'demo." \
    'agent|if .[0].Config.User == "1000:1000" then .[0].Config.User = "0:0" else . end|its user is '"'0:0', not 1000:1000" \
    'agent|.[0].Image = "x"|it has another image' \
    'agent|.[0].HostConfig.PidMode = "host"|it shares the processes or the memory of the host' \
    'agent|.[0].HostConfig.Devices = [{}]|it has devices of the host' \
    'proxy|.[0].HostConfig.UsernsMode = "private"|its users are mapped in another way' \
    'agent|.[0].Mounts += [{Type: "bind", Name: "", Source: "/etc", Destination: "/x", RW: false}]|it mounts /etc at /x' \
    'proxy|.[0].Mounts[0].RW = true|it can write /ca/ca-key.pem' \
    'proxy|.[0].HostConfig.ReadonlyRootfs = false|its root file system is writable'; do
    IFS='|' read -r role filter want <<<"$row"
    sbx down
    : >"$STUB_LOG"
    STUB_WALLS=$filter sbx up
    [ "$status" -eq 1 ] || { echo "$row: status $status" >&2; return 1; }
    [[ $stderr == *"without the settings of the sandbox: $want"*'; it is removed'* ]] || { echo "$row: $stderr" >&2; return 1; }
    [ ! -e "$STUB_LOG.ctr/c/demo.agent" ] && log_lacks 'podman start demo.agent' || { echo "$row" >&2; return 1; }
  done
}

@test "IV-07 a network of another kind stops up before a container uses it" {
  local row filter want net
  for row in 'agent|.[0].internal = false|it has a way out' \
    'agent|.[0].dns_enabled = true|it resolves names' \
    'agent|.[0].labels = {}|it was not made for this project' \
    'agent|.[0].subnets = [{subnet: "fd00::/64"}]|it has not one IPv4 subnet with room for two containers' \
    'proxy|.[0].options = {}|other containers of the host reach it' \
    'proxy|.[0].internal = true|it has no way out'; do
    IFS='|' read -r net filter want <<<"$row"
    sbx up
    [ "$status" -eq 0 ] || { echo "$row: $stderr" >&2; return 1; }
    : >"$STUB_LOG"
    # the stub shows both networks through the filter, so it names the kind
    [ "$net" = agent ] && filter="if .[0].internal then $filter else . end" ||
      filter="if .[0].internal then . else $filter end"
    STUB_NET=$filter sbx up
    assert_error_hint "the network demo.$net is not one of the sandbox: $want" \
      "run '$RUN_HINT down' and '$RUN_HINT up'; if it stays, see 'podman network rm'"
    no_change
    sbx down
    [ -z "$(ls -d "$STUB_LOG".ctr/net.* 2>/dev/null)" ] || return 1
  done
}

@test "IV-07 down keeps a network that only has the name" {
  mkdir -p "$STUB_LOG.ctr"
  echo '10.1.1.0/24 create --label=other=x demo.agent ' >"$STUB_LOG.ctr/net.demo.agent"
  sbx down
  [ "$status" -eq 0 ]
  [ -e "$STUB_LOG.ctr/net.demo.agent" ]
}

@test "AD-100 the agent gets the address of the proxy, and nothing else as a proxy" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent env)" = "HOME=/home/vscode
HTTPS_PROXY=http://10.89.0.2:3128
https_proxy=http://10.89.0.2:3128
HTTP_PROXY=http://10.89.0.2:3128
http_proxy=http://10.89.0.2:3128
NO_PROXY=localhost,127.0.0.1,::1
no_proxy=localhost,127.0.0.1,::1
ALL_PROXY=
all_proxy=
FTP_PROXY=
ftp_proxy=
NODE_USE_ENV_PROXY=1
DISABLE_TELEMETRY=1
DISABLE_ERROR_REPORTING=1
SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt
NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt" ]
  [ -z "$(created_opt proxy env)" ]
  # the health check asks an address that is not the loopback one
  [ "$(created_opt proxy health-cmd)" = '["bash","-c",": </dev/tcp/$HOSTNAME/3128"]' ]
}

@test "IV-02 a container that was not checked never gets its name and never starts" {
  # the check itself fails
  STUB_FAIL=inspect sbx up
  assert_runtime_error 'cannot read the settings of demo.proxy: stub: inspect failed'
  [ -z "$(ls "$STUB_LOG.ctr/c")" ]
  # a crash between create and the check leaves one behind, with other walls
  sbx up
  sbx stop
  mv "$STUB_LOG.ctr/c/demo.agent" "$STUB_LOG.ctr/c/demo.agent.new"
  : >"$STUB_LOG"
  sbx start
  assert_error_hint 'container demo.agent does not exist' "run '$RUN_HINT up'"
  log_lacks 'podman start demo.agent'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_order '^podman rm --force --volumes --ignore demo.agent.new$' '^podman create --name=demo.agent.new ' \
    '^podman inspect --type=container demo.agent.new$' '^podman rename demo.agent.new demo.agent$' '^podman start demo.agent$'
  # down removes such a leftover, too
  mv "$STUB_LOG.ctr/c/demo.agent" "$STUB_LOG.ctr/c/demo.agent.new"
  sbx down
  [ -z "$(ls "$STUB_LOG.ctr/c")" ]
}

@test "LY-05 a mount folder that leads to the config of the sandbox is refused" {
  local d
  for d in "$DEMO" "$LOCAL" "$HOME/.config/sbxctr"; do
    mkdir -p "$d"
    rm -rf mnt-home
    ln -s "$d" mnt-home
    sbx up
    assert_error_hint "mnt-home/ is $d, which contains or is inside the config of the sandbox" \
      'make it a folder of its own' || { echo "$d" >&2; return 1; }
    sbx config validate
    [ "$status" -eq 1 ]
    output_has_error "mnt-home/ is $d, which contains or is inside the config of the sandbox"
  done
  no_change
}

# --- the open proxy (AD-112) ---

OPEN='the proxy is open: the agent reaches all public hosts'

# open_label: the label that says whether the proxy is open, and until when
open_label() { created_opt proxy label | sed -n 's/^sbxctr\.open=//p'; }

@test "AD-112 allow_all_hosts opens the proxy, and each up, start, ps, and proxy-restart warns" {
  local cmd
  write_proj '[proxy]' 'allow_all_hosts = true'
  accepted
  shown allow_all_hosts true project
  for cmd in up up start ps proxy-restart; do
    : >"$STUB_LOG"
    run -0 --separate-stderr "$SCRIPT" $cmd
    warned "$OPEN" "to close it, remove allow_all_hosts from [proxy], and run 'sbxctr proxy-restart'"
    [[ $cmd != ps ]] || no_change
  done
  [ "$(open_label)" = always ]
  [ "$(created_opt proxy restart)" = unless-stopped ]
  proxy_mounts | grep -qx "type=bind,source=$DEMO/sbx-local/mode.conf,target=/config/mode.conf,ro"
  [ "$(cat sbx-local/mode.conf)" = 'acl open any-of all' ]
  : >"$STUB_LOG"
  "$SCRIPT" up
  no_change

  # the file that is left does not open the next proxy
  write_proj '[proxy]' 'allow_all_hosts = false'
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr != *'is open'* ]]
  [ -z "$(open_label)" ]
  run ! grep mode.conf <<<"$(proxy_mounts)"
  run -0 --separate-stderr "$SCRIPT" ps
  [ -z "$stderr" ]
}

@test "AD-112 a wrong value of allow_all_hosts ends up, and does not count as false or true" {
  local v
  for v in '"yes"' 1 '"True"' '""'; do
    write_proj '[proxy]' "allow_all_hosts = $v"
    refused "[proxy] allow_all_hosts is '$(tr -d '"' <<<"$v")'"
  done
  for v in $'[proxy]\nallow_all_hosts = [true]' $'[agent]\nallow_all_hosts = true'; do
    write_proj "$v"
    : >"$STUB_LOG"
    run -1 --separate-stderr "$SCRIPT" up
    stderr_has_line "sbxctr: error: allow_all_hosts for [proxy] in $PROJFILE cannot be used"
    no_change
  done
}

@test "AD-112 the project decides about allow_all_hosts of the user file" {
  write_conf '[proxy]' 'allow_all_hosts = true'
  write_proj '[proxy]' 'allow_all_hosts = false'
  "$SCRIPT" up
  [ -z "$(open_label)" ]
  write_proj '[proxy]'
  "$SCRIPT" up
  [ "$(open_label)" = always ]
  # an own list or own rules of the project count, too
  local key
  for key in 'allowed_hosts = []' 'allowed_hosts_file = "hosts.txt"' 'squid_file = "my.conf"'; do
    write_proj '[proxy]' "$key"
    run -0 --separate-stderr "$SCRIPT" up
    [[ $stderr != *'is open'* ]]
    [ -z "$(open_label)" ]
  done
}

@test "AD-112 an own squid_file cannot be opened" {
  write_proj '[proxy]' 'allow_all_hosts = true' 'squid_file = "my.conf"'
  refused 'allow_all_hosts and squid_file in [proxy] exclude each other, as sbxctr does not change your rules'
  write_proj '[proxy]' 'squid_file = "my.conf"'
  "$SCRIPT" up
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" proxy-restart --allow-all-hosts
  assert_error_hint "--allow-all-hosts does not work with squid_file $DEMO/my.conf, as sbxctr does not change your rules" \
    'remove squid_file from [proxy], or open the hosts in your file'
  no_change
  # nor a new one in a proxy that is open now
  write_proj '[proxy]'
  "$SCRIPT" proxy-restart --allow-all-hosts
  write_proj '[proxy]' 'squid_file = "my.conf"'
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" up
  assert_error_hint "the proxy is open until it stops, and squid_file $DEMO/my.conf cannot change that" \
    "run 'sbxctr proxy-restart' to use squid_file"
  no_change
}

@test "AD-112 a proxy image without the open mode is refused before any change" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  STUB_NO_MODE=1 run -1 --separate-stderr "$SCRIPT" proxy-restart --allow-all-hosts
  assert_error_hint 'the proxy image cannot open all hosts; the proxy is not changed' \
    "run 'sbxctr update' to get version 2.5.0 or later"
  no_change
  [ ! -e sbx-local/mode.conf ] && [ ! -e sbx-local/mode.conf.new ]
}

@test "AD-112 proxy-restart --allow-all-hosts lasts until the next proxy-restart, and up keeps it" {
  local hint="to close it, run 'sbxctr proxy-restart'"
  "$SCRIPT" up
  run -0 --separate-stderr "$SCRIPT" proxy-restart --allow-all-hosts
  warned "$OPEN" "$hint"
  [ "$(open_label)" = until-stop ]
  # not after a reboot
  [ "$(created_opt proxy restart)" = on-failure ]
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  warned "$OPEN" "$hint"
  no_change
  # a proxy that is new for another reason stays open too
  write_proj '[proxy]' 'allowed_hosts = ["b.org"]'
  run -0 --separate-stderr "$SCRIPT" up
  warned "$OPEN" "$hint"
  grep -q '^podman create --name=demo.proxy.new ' "$STUB_LOG"
  [ "$(open_label)" = until-stop ]
  run -0 --separate-stderr "$SCRIPT" proxy-restart
  [[ $stderr != *'is open'* ]]
  [ -z "$(open_label)" ]
}

@test "AD-112 a proxy that was open until it stopped does not start again" {
  "$SCRIPT" up
  "$SCRIPT" proxy-restart --allow-all-hosts
  "$SCRIPT" stop
  run -0 --separate-stderr "$SCRIPT" ps
  [ -z "$stderr" ]
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" start
  assert_error_hint 'container demo.proxy was open for all hosts only until it stopped' "run 'sbxctr up' for a new one"
  no_change
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr != *'is open'* ]]
  [ -z "$(open_label)" ]
  "$SCRIPT" proxy-restart --allow-all-hosts
  "$SCRIPT" down
  "$SCRIPT" up
  [ -z "$(open_label)" ]
}
