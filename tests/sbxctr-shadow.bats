#!/usr/bin/env bats
# Tests of sbxctr.sh version 8 shadows: shadow, shadow --ack, stale
# detection, diff, stale shadows on up, config validate of the project part,
# and the invariant checks on the merged compose config. Rule IDs come from
# docs/spec-layout-v2.md (SH, DF, ST, CM-09, IV, HN); the invariant tests
# run the real docker-compose through the stub's config call
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
}

teardown() {
  teardown_fixture
}

# The SHADOWS record that make_shadow or SH-02 writes for base file $1
record_of() {
  printf '%s\t%s\t%s\t%s' "$1" "$(manifest_value source)" \
    "$(manifest_value commit)" "$(sha_of "$BASE/$1")"
}

# The stale refusal step of ST-02 for file $1, as an ERE; the line may carry
# the program prefix or be the hint line of HN-01
stale_hint_re() {
  printf '^(sbxctr\\.sh: |hint: )?%s$' "$(re_escape "run '$RUN_HINT diff $1', merge into sbx-local/$1, then '$RUN_HINT shadow --ack $1'; or set [project] stale_shadow = \"warn\"")"
}

# Edits the shadow sbx-local/compose.yaml with the awk program $1, which
# sees the agent block with a=1 (after the line "  agent:")
edit_agent() {
  [ -f "$LOCAL/compose.yaml" ] || make_shadow compose.yaml
  awk "/^  agent:\$/ { a = 1 } $1 { print }" "$LOCAL/compose.yaml" >"$TMP/compose.new"
  mv "$TMP/compose.new" "$LOCAL/compose.yaml"
}

# The agent gets network_mode host
agent_network_host() {
  edit_agent 'a && !n && /^    network_mode: none$/ { sub(/none/, "host"); n = 1 }'
}

# The agent drops only NET_RAW
agent_cap_drop_net_raw() {
  edit_agent 'a && !d && /^    <<: \*hardening$/ { print; print "    cap_drop: [NET_RAW]"; d = 1; next }'
}

# The agent bind-mounts source $1 at /opt/policy
agent_bind() {
  edit_agent "a && /^      - \\.\\.\\/mnt-workspaces:\\/workspaces\$/ { print; print \"      - $1:/opt/policy:ro\"; next }"
}

# Sets up the conflict of AC6 on the branch dev of the base repo: a commit
# that changes line 1 of sbx-base/squid.conf, a shadow with a local edit of
# line 1, then a commit that changes the same line again, and an update
ac6_conflict() {
  export SBXCTR_BASE_REF=dev
  base_change dev "sed -i '1s/.*/# base one/' sbx-base/squid.conf"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "update 1: $stderr" >&2; return 1; }
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "shadow: $stderr" >&2; return 1; }
  sed -i '1s/.*/# local/' "$LOCAL/squid.conf"
  base_change dev "sed -i '1s/.*/# base two/' sbx-base/squid.conf"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "update 2: $stderr" >&2; return 1; }
}

# The agent adds the capabilities $1 (a YAML flow list such as [NET_ADMIN])
agent_cap_add() {
  edit_agent "a && !d && /^    <<: \\*hardening\$/ { print; print \"    cap_add: $1\"; d = 1; next }"
}

@test "SH-02 shadow copies the base file and writes the record" {
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "squid.conf Shadowed sbx-local/squid.conf" ]
  cmp "$LOCAL/squid.conf" "$BASE/squid.conf"
  cmp "$LOCAL/.ancestor/squid.conf" "$BASE/squid.conf"
  [ "$(stat -c %a "$LOCAL/squid.conf")" = 644 ]
  [ "$(shadow_records)" = "$(record_of squid.conf)" ]
  [ "$(head -n 1 "$LOCAL/SHADOWS")" = '# sbxctr shadows' ]
}

@test "SH-02 OUT-10 OUT-06 shadow prints the status line, then the next steps as a command block" {
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "squid.conf Shadowed sbx-local/squid.conf" ]
  local want
  want="
Next steps:
  # edit sbx-local/squid.conf, then:
  $RUN_HINT up"
  [ "$(tail -n 4 <<<"$output")" = "$want" ] || { echo "$output" >&2; return 1; }
  [[ $output != *"edit sbx-local/squid.conf:"* ]]
  no_prog_prefix
}

@test "SH-02 OUT-01 shadow --console tty prints the done glyph" {
  sbx shadow --console tty squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ ${lines[0]} =~ ^\ ✔\ squid\.conf\ \ +Shadowed\ \ +sbx-local/squid\.conf$ ]] ||
    { echo "$output" >&2; return 1; }
  no_color_codes
}

@test "OUT-04 shadow takes --console plain; an invalid value is a usage error" {
  export SBXCTR_CONSOLE=tty
  sbx shadow --console plain squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "squid.conf Shadowed sbx-local/squid.conf" ]
  sbx shadow --console bogus compose.yaml
  assert_usage_error "shadow: --console 'bogus' is invalid" shadow '' 'use auto, tty, or plain'
  [ ! -e "$LOCAL/compose.yaml" ]
}

@test "OUT-04 an invalid SBXCTR_CONSOLE warns once on shadow and uses auto" {
  export SBXCTR_CONSOLE=yes
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  stderr_has_line "sbxctr.sh: warning: SBXCTR_CONSOLE is 'yes'; using auto"
  [ "${lines[0]}" = "squid.conf Shadowed sbx-local/squid.conf" ]
}

@test "SH-01 SH-02 the record holds source, commit, and the ancestor sha256" {
  sbx shadow compose.yaml
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(shadow_records)" = "compose.yaml	$(manifest_value source)	$FIX_COMMIT	$(sha_of "$BASE/compose.yaml")" ]
}

@test "SH-01 SHADOWS records are sorted by name" {
  sbx shadow squid.conf
  [ "$status" -eq 0 ]
  sbx shadow compose.yaml
  [ "$status" -eq 0 ]
  sbx shadow acceptance.sh
  [ "$status" -eq 0 ]
  [ "$(shadow_records | cut -f1 | tr '\n' ' ')" = "acceptance.sh compose.yaml squid.conf " ]
}

@test "SH-01 MF-03 the record of a branch base holds its source and commit" {
  rewrite_manifest "dev+${FIX_COMMIT:0:7}" "$BASE_REPO" dev "$FIX_COMMIT"
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(shadow_records)" = "squid.conf	$BASE_REPO	$FIX_COMMIT	$(sha_of "$BASE/squid.conf")" ]
}

@test "SH-02 LY-04 a name that is not a base file is refused" {
  local f
  for f in nope.conf MANIFEST SHADOWS IMAGES.lock .ancestor images \
    sbx-base/squid.conf ../squid.conf; do
    sbx shadow "$f"
    assert_error_hint "'$f' is not a base file" "see 'ls $DEMO/sbx-base'" ||
      { echo "name: $f" >&2; return 1; }
  done
  [ "$(entries "$LOCAL")" = "SHADOWS " ]
}

@test "SH-02 an existing shadow sbx-local/<f> is refused" {
  make_shadow squid.conf
  printf 'mine\n' >"$LOCAL/squid.conf"
  sbx shadow squid.conf
  assert_error_hint "sbx-local/squid.conf exists" \
    "edit it, or run '$RUN_HINT shadow --ack squid.conf' after an update"
  [ "$(cat "$LOCAL/squid.conf")" = mine ]
  [ "$(shadow_records)" = "$(record_of squid.conf)" ]
}

@test "SH-02 SH-06 an untracked sbx-local/<f> is refused with the SH-06 text" {
  printf 'mine\n' >"$LOCAL/squid.conf"
  sbx shadow squid.conf
  assert_error_hint "sbx-local/squid.conf overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow squid.conf', and copy your changes back"
  [ "$(cat "$LOCAL/squid.conf")" = mine ]
  [ -z "$(shadow_records)" ]
}

@test "SH-02 SH-07 config mounts --update on an untracked local file gives the SH-06 text" {
  printf 'services: {}\n' >"$MOUNTS_FILE"
  sbx config mounts --update
  assert_error_hint "sbx-local/compose.mounts.yaml overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow compose.mounts.yaml', and copy your changes back"
  [ "$(cat "$MOUNTS_FILE")" = 'services: {}' ]
  [ -z "$(shadow_records)" ]
}

@test "SH-02 a leftover record and ancestor are replaced" {
  make_shadow squid.conf
  rm "$LOCAL/squid.conf"
  printf 'old\n' >"$LOCAL/.ancestor/squid.conf"
  change_base squid.conf '# newer base'
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(shadow_records)" = "$(record_of squid.conf)" ]
  cmp "$LOCAL/.ancestor/squid.conf" "$BASE/squid.conf"
  cmp "$LOCAL/squid.conf" "$BASE/squid.conf"
}

@test "SH-02 CM-01 shadow works from a subfolder of the project" {
  cd "$WS/demo"
  sbx shadow squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -f "$LOCAL/squid.conf" ]
  [ ! -e "$WS/demo/sbx-local" ]
}

# --- shadow --ack (SH-03) ---

@test "SH-03 --ack takes the current base file as the ancestor; the shadow stays" {
  make_shadow squid.conf
  printf '# mine\n' >>"$LOCAL/squid.conf"
  cp "$LOCAL/squid.conf" "$TMP/mine"
  release_v9_squid
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sbx shadow --ack squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "squid.conf Acknowledged v9" ]
  cmp "$LOCAL/.ancestor/squid.conf" "$BASE/squid.conf"
  [ "$(shadow_records)" = "squid.conf	$(manifest_value source)	$NEW_SHA	$(sha_of "$BASE/squid.conf")" ]
  cmp "$LOCAL/squid.conf" "$TMP/mine"
}

@test "SH-03 --ack of a file gone from the base makes it an extra file" {
  make_shadow acceptance.sh
  make_shadow squid.conf
  remove_base acceptance.sh
  sbx shadow --ack acceptance.sh
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "acceptance.sh Extra no longer in the base
hint: remove sbx-local/acceptance.sh if you do not need it" ]
  [ "$(shadow_records | cut -f1)" = squid.conf ]
  [ ! -e "$LOCAL/.ancestor/acceptance.sh" ]
  [ -f "$LOCAL/acceptance.sh" ]
}

@test "SH-03 OUT-01 the extra-file line has the warning glyph in the tty form" {
  make_shadow acceptance.sh
  remove_base acceptance.sh
  sbx shadow --ack --console tty acceptance.sh
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output =~ ^\ !\ acceptance\.sh\ \ +Extra\ \ +no\ longer\ in\ the\ base$'\n'\ +hint:\ remove\ sbx-local/acceptance\.sh\  ]] ||
    { echo "$output" >&2; return 1; }
}

@test "SH-03 --ack needs a record" {
  sbx shadow --ack squid.conf
  assert_runtime_error "squid.conf is not shadowed"
}

# --- stale shadows (SH-04, SH-05, ST) ---

@test "SH-04 ST-02 AC5 refuse: up lists the stale shadow and runs no compose command" {
  make_shadow squid.conf
  make_shadow compose.podman.yaml
  release_v9_squid
  sbx update --base --yes
  [ "$status" -eq 0 ]
  : >"$STUB_LOG"
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: stale shadow: squid.conf (base changed since the shadow)"
  grep -Eq "$(stale_hint_re squid.conf)" <<<"$stderr"
  [[ $stderr != *"stale shadow: compose.podman.yaml"* ]]
  no_compose_call
}

@test "SH-04 a shadow whose base file was removed is stale" {
  make_shadow acceptance.sh
  remove_base acceptance.sh
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: stale shadow: acceptance.sh (base changed since the shadow)"
  no_compose_call
}

@test "SH-04 an edited shadow of an unchanged base is not stale" {
  make_shadow squid.conf
  printf '# mine\n' >>"$LOCAL/squid.conf"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *stale* ]]
  log_has 'docker-compose up'
}

@test "ST-02 AC5 warn: up warns about the stale shadow and starts" {
  make_shadow squid.conf
  change_base squid.conf '# changed'
  set_key project stale_shadow warn
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "stale shadow: squid.conf" "run '$RUN_HINT diff squid.conf'"
  log_has 'docker-compose up'
}

@test "ST-03 AC5 update never refuses for stale shadows and lists them" {
  make_shadow squid.conf
  set_key project stale_shadow refuse
  release_v9_squid
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "squid.conf Stale base changed since the shadow" "run '$RUN_HINT diff squid.conf'"
  [[ $output != *"stale shadows:"* ]]
}

@test "ST-04 up --unsafe does not skip the stale check" {
  make_shadow squid.conf
  change_base squid.conf '# changed'
  sbx up --unsafe
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: stale shadow: squid.conf (base changed since the shadow)"
  no_compose_call
}

@test "ST-01 an invalid stale_shadow dies" {
  make_shadow squid.conf
  change_base squid.conf '# changed'
  set_key project stale_shadow maybe
  sbx up
  assert_error_hint "stale_shadow 'maybe' is invalid" "use refuse or warn"
  no_compose_call
}

@test "SH-05 up ignores a record whose sbx-local/<f> is missing" {
  make_shadow squid.conf
  rm "$LOCAL/squid.conf"
  change_base squid.conf '# changed'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *stale* ]]
  [ "$(compose_var SBX_SQUID_CONF)" = "$BASE/squid.conf" ]
}

@test "SH-05 config validate warns about a record whose sbx-local/<f> is missing" {
  make_shadow squid.conf
  rm "$LOCAL/squid.conf"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # OUT-08: a warning status line with the matching word, not an error
  grep -Eq '^(sbx-local/)?squid\.conf Missing( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(error_count)" -eq 0 ]
}

# --- untracked files in sbx-local/ (SH-06) ---

@test "SH-06 CM-09 config validate reports an untracked override" {
  cp "$BASE/squid.conf" "$LOCAL/squid.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/squid.conf overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow squid.conf', and copy your changes back"
  no_hint
}

@test "SH-06 up refuses an untracked override" {
  cp "$BASE/squid.conf" "$LOCAL/squid.conf"
  sbx up
  assert_error_hint "sbx-local/squid.conf overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow squid.conf', and copy your changes back"
  log_lacks 'docker-compose up'
}

@test "SH-06 extra files and folders in sbx-local/ are allowed" {
  printf 'notes\n' >"$LOCAL/notes.txt"
  mkdir -p "$LOCAL/custom/sub"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
}

# --- diff (DF) ---

@test "DF-01 diff of a file without a record dies" {
  sbx diff squid.conf
  assert_runtime_error "squid.conf is not shadowed"
}

@test "DF-01 diff needs the shadow and its ancestor" {
  make_shadow squid.conf
  rm "$LOCAL/.ancestor/squid.conf"
  sbx diff squid.conf
  assert_runtime_error "squid.conf is not shadowed"
  make_shadow compose.yaml
  rm "$LOCAL/compose.yaml"
  sbx diff compose.yaml
  assert_runtime_error "compose.yaml is not shadowed"
}

@test "DF-02 DF-03 diff of an unchanged shadow prints the file and exits 0" {
  make_shadow squid.conf
  sbx diff squid.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  printf '%s\n' "$output" | assert_file_is "$BASE/squid.conf"
}

@test "DF-02 DF-03 AC6 conflicting changes print diff3 markers and exit 1" {
  ac6_conflict
  [ "$(manifest_value version)" = "dev+${NEW_SHA:0:7}" ]
  sbx diff squid.conf
  [ "$status" -eq 1 ] || { echo "status $status: $stderr" >&2; return 1; }
  [[ $output == *$'<<<<<<< sbx-local/squid.conf\n# local\n||||||| ancestor\n# base one\n=======\n# base two\n>>>>>>> sbx-base/squid.conf\n'* ]] ||
    { echo "$output" >&2; return 1; }
}

@test "DF-03 DF-04 AC6 a clean merge after a branch update exits 0" {
  export SBXCTR_BASE_REF=dev
  base_change dev 'printf "# base\n" >>sbx-base/squid.conf'
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  make_shadow squid.conf
  sed -i '1s/.*/# local first line/' "$LOCAL/squid.conf"
  base_change dev 'printf "# base again\n" >>sbx-base/squid.conf'
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sbx diff squid.conf
  [ "$status" -eq 0 ] || { echo "status $status: $output" >&2; return 1; }
  [ "${lines[0]}" = "# local first line" ]
  output_has_line "# base again"
  [[ $output != *'<<<<<<<'* ]]
}

@test "DF-02 a removed base file compares as an empty file" {
  make_shadow acceptance.sh
  remove_base acceptance.sh
  sbx diff acceptance.sh
  [ "$status" -eq 0 ] || { echo "status $status: $stderr" >&2; return 1; }
  [ -z "$output" ]
}

@test "DF-04 diff writes nothing and needs no network" {
  make_shadow squid.conf
  change_base squid.conf '# changed'
  unset SBXCTR_GITHUB_URL
  tree_sum "$DEMO" >"$TMP/before"
  sbx diff squid.conf
  [ "$status" -eq 0 ]
  output_has_line '# changed'
  tree_sum "$DEMO" | diff "$TMP/before" -
  log_lacks curl
}

# --- config validate, project part (CM-09) ---

@test "CM-09 a clean project prints the success line with mounts and shadows" {
  make_shadow squid.conf
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "local files OK 0 mounts, 1 shadows"
}

@test "CM-09 BUG-17 an edited base file is an error whose fix keeps the edits" {
  edit_base squid.conf '# edited'
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/squid.conf was edited (hash differs from MANIFEST)" \
    "to keep the edits, copy the file away, run '$RUN_HINT update --base', then '$RUN_HINT shadow squid.conf', and reapply them"
}

@test "CM-09 a missing base file is an error" {
  remove_base acceptance.sh
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/acceptance.sh missing" "run '$RUN_HINT update --base'"
}

@test "CM-09 BUG-17 a base file without a record in MANIFEST is an error whose fix keeps it" {
  base_unlock
  printf 'x\n' >"$BASE/extra.conf"
  base_lock
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/extra.conf is not in MANIFEST" \
    "move it away; '$RUN_HINT update' would remove it"
}

@test "CM-09 MF-02 a MANIFEST with a higher format is an error" {
  base_unlock
  sed -i 's/^format\t1$/format\t3/' "$BASE/MANIFEST"
  base_lock
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/MANIFEST has format 3; this sbxctr.sh supports 1" \
    "install a newer sbxctr.sh"
}

@test "CM-09 O99 a MANIFEST that is not valid names update as the fix, also as the hint" {
  base_unlock
  printf 'file\tnohash\tx.conf\n' >>"$BASE/MANIFEST"
  base_lock
  local e="sbx-base/MANIFEST has an invalid file record: file"$'\t'"nohash"$'\t'"x.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "$e" "run '$RUN_HINT update --base'"
  sbx shadow squid.conf
  assert_error_hint "$e" "run '$RUN_HINT update --base'"
}

@test "CM-09 O99 a line of SHADOWS that is no record is an error with its fix" {
  make_shadow squid.conf
  printf 'bogus line\n' >>"$LOCAL/SHADOWS"
  local n
  n=$(wc -l <"$LOCAL/SHADOWS")
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/SHADOWS:$n: not a record: bogus line" \
    "remove the line, then run '$RUN_HINT config validate' again"
}

@test "CM-09 a record whose ancestor is missing is an error" {
  make_shadow squid.conf
  rm "$LOCAL/.ancestor/squid.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "SHADOWS lists squid.conf, but sbx-local/.ancestor/squid.conf is missing" \
    "run '$RUN_HINT shadow --ack squid.conf'"
}

@test "CM-09 an ancestor that does not match its record is an error" {
  make_shadow squid.conf
  printf 'x\n' >>"$LOCAL/.ancestor/squid.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/.ancestor/squid.conf does not match its SHADOWS hash" \
    "run '$RUN_HINT shadow --ack squid.conf'"
}

@test "CM-09 MF-01 BUG-17 an edited file below sbx-base/images/ is an error whose fix keeps the edits" {
  edit_base images/agent/Dockerfile '# edited'
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/images/agent/Dockerfile was edited (hash differs from MANIFEST)" \
    "copy the file away, run '$RUN_HINT update --base', and put the changes into an image of your own (INSTRUCTIONS.md, \"Custom images\")"
}

@test "CM-09 MF-01 BUG-17 a file below sbx-base/images/ without a record is an error whose fix keeps it" {
  base_unlock
  printf 'x\n' >"$BASE/images/agent/extra.sh"
  base_lock
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/images/agent/extra.sh is not in MANIFEST" \
    "move it away; '$RUN_HINT update' would remove it"
}

@test "CM-09 a stale shadow is a warning" {
  make_shadow squid.conf
  change_base squid.conf '# changed'
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # CM-09, OUT-10: the warning is the status line "<f> Stale"
  grep -Eq '^squid\.conf Stale( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(error_count)" -eq 0 ]
}

@test "CM-09 SY-01 SY-02 WS-02 ST-01 IM-03 invalid keys are errors" {
  unset SBXCTR_BASE_REPO
  set_key project base_repo http://example.com/x.git
  set_key project base_ref abc1234
  set_key project stale_shadow maybe
  set_key agent working_dir Bad
  set_key proxy pull_policy sometimes
  sbx config validate
  [ "$status" -eq 1 ]
  local l
  for l in "base_repo 'http://example.com/x.git' is invalid" \
    "base_ref 'abc1234' looks like a partial commit hash" \
    "stale_shadow 'maybe' is invalid" \
    "[agent] working_dir 'Bad' is invalid" \
    "[proxy] pull_policy 'sometimes' is invalid"; do
    output_has_error_start "$l" || return 1
  done
}

@test "CM-09 AD-75 a local base_repo inside mnt-workspaces/ is an error" {
  unset SBXCTR_BASE_REPO
  cp -a "$BASE_REPO" "$WS/sbx.git"
  set_key project base_repo "$WS/sbx.git"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error_start "base_repo $WS/sbx.git is writable by the agent"
}

@test "CM-09 errors of several steps are all reported" {
  edit_base compose.podman.yaml '# edited'
  make_shadow squid.conf
  rm "$LOCAL/.ancestor/squid.conf"
  set_key project stale_shadow maybe
  sbx config validate
  [ "$status" -eq 1 ]
  [ "$(error_count)" -ge 3 ]
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
  [[ $output != *"local files OK"* ]]
}

# --- invariant checks (IV, AC7) ---

@test "IV-01 up checks the merged config of the effective compose files" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  make_shadow compose.yaml
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q "^docker-compose config --format json | COMPOSE_FILE=$LOCAL/compose.yaml:$BASE/compose.podman.yaml:$BASE/compose.mounts.yaml:/" "$STUB_LOG"
  assert_order '^docker-compose config --format json' '^docker-compose up'
}

@test "IV-02 IV-03 AC7 an agent network_mode other than none refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_network_host
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent network_mode is 'host', not none"
  # IV-03 with HN-01: the refusal line, then its hint line, end stderr
  [ "$(tail -n 2 <<<"$stderr" | head -n 1)" = 'sbxctr.sh: error: refusing to start' ] ||
    { echo "$stderr" >&2; return 1; }
  [[ $(tail -n 1 <<<"$stderr") == "hint: "* ]]
  log_lacks 'docker-compose up'
}

@test "IV-01 IV-02 AD-75 an agent cap_add refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_cap_add '[NET_ADMIN]'
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent cap_add adds NET_ADMIN"
  log_lacks 'docker-compose up'
}

@test "IV-02 AD-75 cap_add names every added capability, comma-separated" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_cap_add '[NET_ADMIN, SYS_PTRACE]'
  sbx config validate
  [ "$status" -eq 1 ]
  grep -Eq " Error (invariant: )?(agent )?(cap_add )?(adds )?NET_ADMIN, ?SYS_PTRACE\$" <<<"$output" ||
    { echo "$output" >&2; return 1; }
}

@test "IV-01 an empty agent cap_add passes" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_cap_add '[]'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *cap_add* ]]
}

@test "IV-04 AC7 up --unsafe warns about the failed check and starts" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_network_host
  sbx up --unsafe
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q "warning: .*agent network_mode is 'host', not none" <<<"$stderr"
  stderr_has_line "sbxctr.sh: warning: --unsafe: starting despite failed invariant checks"
  log_has 'docker-compose up'
}

@test "IV-02 an agent cap_drop without ALL refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_cap_drop_net_raw
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent cap_drop does not contain ALL"
  log_lacks 'docker-compose up'
}

@test "IV-02 a bind mount of ../sbx-local into the agent refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_bind ../sbx-local
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent mounts $LOCAL, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
  log_lacks 'docker-compose up'
}

@test "IV-01 a mounts-file entry of a file in sbx-base/ refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  make_shadow compose.mounts.yaml
  printf 'services:\n  agent:\n    volumes:\n      - "../sbx-base/squid.conf:/home/vscode/squid.conf:ro"\n' >"$MOUNTS_FILE"
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent mounts $BASE/squid.conf, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
  log_lacks 'docker-compose up'
}

@test "IV-01 a mounts-file entry of the project root refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  make_shadow compose.mounts.yaml
  printf 'services:\n  agent:\n    volumes:\n      - "..:/home/vscode/proj"\n' >"$MOUNTS_FILE"
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent mounts $DEMO, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
  log_lacks 'docker-compose up'
}

@test "IV-01 a bind mount of / refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_bind /
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent mounts /, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
  log_lacks 'docker-compose up'
}

@test "IV-01 a bind mount of sbxctr.toml refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_bind ../sbxctr.toml
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent mounts $DEMO/sbxctr.toml, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
  log_lacks 'docker-compose up'
}

@test "IV-01 a mounts-file entry of the user config folder refuses up" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  mkdir -p "$XDG_CONFIG_HOME/sbxctr"
  make_shadow compose.mounts.yaml
  printf 'services:\n  agent:\n    volumes:\n      - "%s:/home/vscode/cfg:ro"\n' "$XDG_CONFIG_HOME/sbxctr" >"$MOUNTS_FILE"
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: invariant: agent mounts $XDG_CONFIG_HOME/sbxctr, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
  log_lacks 'docker-compose up'
}

@test "IV-01 sources are compared after realpath" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  ln -s "$BASE" "$TMP/base-link"
  agent_bind "$TMP/base-link"
  sbx up
  [ "$status" -eq 1 ]
  grep -q "^sbxctr\.sh: error: invariant: agent mounts .*, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config$" <<<"$stderr"
  log_lacks 'docker-compose up'
}

@test "IV-01 config validate reports a failed invariant as an error" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_network_host
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_status "invariants Error agent network_mode is 'host', not none" \
    "fix the compose files in sbx-local/"
}

# Makes docker-compose config fail with two lines of error output; the last
# one holds '; run', which must not be split into the hint
config_fails() {
  export STUB_CONFIG_RC=1
  export STUB_CONFIG_ERR='time=x level=warning msg="ignored"
service "agent": variable X is missing; run it with X set'
  CONFIG_ERR_LINE='docker-compose config failed: service "agent": variable X is missing; run it with X set'
}
readonly OLD_BASE_HINT="sbx-base/ may be older than this sbxctr; run '$RUN_HINT update --base'"

@test "CM-09 O99 config validate without docker-compose or jq names the fix" {
  local path=$PATH t
  for t in docker-compose $(! is_script || echo jq); do
    PATH=$path
    hide_command "$t"
    sbx config validate
    [ "$status" -eq 1 ]
    output_has_status "invariants Error $t not found" "install it; '$RUN_HINT doctor' lists the required tools" ||
      { echo "$t: $output$stderr" >&2; return 1; }
    [ -z "$stderr" ] || { echo "$t: $stderr" >&2; return 1; }
  done
}

@test "IV-03 O99 the refusal of up has the fix of config validate as its hint" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  agent_network_host
  sbx up
  [ "$status" -eq 1 ]
  next_hint 'sbxctr.sh: error: refusing to start' \
    "fix the compose files in sbx-local/" "$stderr"
  # a hint never proposes to skip the checks
  [[ $stderr != *--unsafe* ]]
}

@test "IV-05 a failing docker-compose config stops up with Compose's last error line" {
  config_fails
  sbx up
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $CONFIG_ERR_LINE
hint: $OLD_BASE_HINT" ] || { echo "$stderr" >&2; return 1; }
  log_lacks 'docker-compose up'
}

@test "IV-05 a failing docker-compose config stops proxy-restart the same way" {
  config_fails
  sbx proxy-restart
  assert_error_hint "$CONFIG_ERR_LINE" "$OLD_BASE_HINT"
  log_lacks 'docker-compose up'
}

@test "IV-05 a docker-compose config that fails without a message has no empty details" {
  export STUB_CONFIG_RC=1 STUB_CONFIG_ERR=''
  sbx up
  assert_error_hint "docker-compose config failed" "$OLD_BASE_HINT"
}

@test "IV-05 O99 config validate reports a failing docker-compose config with the hint" {
  config_fails
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_status "invariants Error $CONFIG_ERR_LINE" "$OLD_BASE_HINT"
  [ -z "$stderr" ] || { echo "$stderr" >&2; return 1; }
}

@test "IV-05 the message names a variable that sbxctr does not export" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  make_shadow compose.yaml
  printf 'x-new: ${SBX_NEW_VARIABLE:?}\n' >>"$LOCAL/compose.yaml"
  sbx up
  [ "$status" -eq 1 ]
  grep -q '^sbxctr\.sh: error: docker-compose config failed: .*SBX_NEW_VARIABLE' <<<"$stderr" ||
    { echo "$stderr" >&2; return 1; }
}

@test "IV-06 with the broker off the check gets the broker placeholders" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^SBXI_GH_APPS_CLIENT_ID=.+' "$STUB_LOG.env.config"
  grep -Eq '^SBXI_GH_APPS_TOKEN_REPOS=.+' "$STUB_LOG.env.config"
}
