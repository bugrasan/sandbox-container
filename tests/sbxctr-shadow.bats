#!/usr/bin/env bats
# Tests of sbxctr.sh version 8 shadows: shadow, shadow --ack, stale
# detection, diff, stale shadows on up, config validate of the project part,
# and the walls of the containers. Rule IDs come from docs/spec-layout-v2.md
# (SH, DF, ST, CM-09, IV, HN)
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

# Sets up the conflict of AC6 on the branch dev of the base repo: a commit
# that changes line 1 of sbx-base/other.conf, a shadow with a local edit of
# line 1, then a commit that changes the same line again, and an update
ac6_conflict() {
  export SBXCTR_BASE_REF=dev
  base_change dev "sed -i '1s/.*/# base one/' sbx-base/other.conf"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "update 1: $stderr" >&2; return 1; }
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "shadow: $stderr" >&2; return 1; }
  sed -i '1s/.*/# local/' "$LOCAL/other.conf"
  base_change dev "sed -i '1s/.*/# base two/' sbx-base/other.conf"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "update 2: $stderr" >&2; return 1; }
}

@test "SH-02 shadow copies the base file and writes the record" {
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "other.conf Shadowed sbx-local/other.conf" ]
  cmp "$LOCAL/other.conf" "$BASE/other.conf"
  cmp "$LOCAL/.ancestor/other.conf" "$BASE/other.conf"
  [ "$(stat -c %a "$LOCAL/other.conf")" = 644 ]
  [ "$(shadow_records)" = "$(record_of other.conf)" ]
  [ "$(head -n 1 "$LOCAL/SHADOWS")" = '# sbxctr shadows' ]
}

@test "SH-02 OUT-10 OUT-06 shadow prints the status line, then the next steps as a command block" {
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "other.conf Shadowed sbx-local/other.conf" ]
  local want
  want="
Next steps:
  # edit sbx-local/other.conf, then:
  $RUN_HINT up"
  [ "$(tail -n 4 <<<"$output")" = "$want" ] || { echo "$output" >&2; return 1; }
  [[ $output != *"edit sbx-local/other.conf:"* ]]
  no_prog_prefix
}

@test "SH-02 OUT-01 shadow --console tty prints the done glyph" {
  sbx shadow --console tty other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ ${lines[0]} =~ ^\ ✔\ other\.conf\ \ +Shadowed\ \ +sbx-local/other\.conf$ ]] ||
    { echo "$output" >&2; return 1; }
  no_color_codes
}

@test "OUT-04 shadow takes --console plain; an invalid value is a usage error" {
  export SBXCTR_CONSOLE=tty
  sbx shadow --console plain other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "other.conf Shadowed sbx-local/other.conf" ]
  sbx shadow --console bogus acceptance.sh
  assert_usage_error "shadow: --console 'bogus' is invalid" shadow '' 'use auto, tty, or plain'
  [ ! -e "$LOCAL/acceptance.sh" ]
}

@test "OUT-04 an invalid SBXCTR_CONSOLE warns once on shadow and uses auto" {
  export SBXCTR_CONSOLE=yes
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  stderr_has_line "sbxctr.sh: warning: SBXCTR_CONSOLE is 'yes'; using auto"
  [ "${lines[0]}" = "other.conf Shadowed sbx-local/other.conf" ]
}

@test "SH-01 SH-02 the record holds source, commit, and the ancestor sha256" {
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(shadow_records)" = "other.conf	$(manifest_value source)	$FIX_COMMIT	$(sha_of "$BASE/other.conf")" ]
}

@test "SH-01 SHADOWS records are sorted by name" {
  sbx shadow other.conf
  [ "$status" -eq 0 ]
  sbx shadow acceptance.sh
  [ "$status" -eq 0 ]
  [ "$(shadow_records | cut -f1 | tr '\n' ' ')" = "acceptance.sh other.conf " ]
}

@test "SH-01 MF-03 the record of a branch base holds its source and commit" {
  rewrite_manifest "dev+${FIX_COMMIT:0:7}" "$BASE_REPO" dev "$FIX_COMMIT"
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(shadow_records)" = "other.conf	$BASE_REPO	$FIX_COMMIT	$(sha_of "$BASE/other.conf")" ]
}

@test "SH-02 LY-04 a name that is not a base file is refused" {
  local f
  for f in nope.conf MANIFEST SHADOWS IMAGES.lock .ancestor images \
    sbx-base/other.conf ../other.conf; do
    sbx shadow "$f"
    assert_error_hint "'$f' is not a base file" "see 'ls $DEMO/sbx-base'" ||
      { echo "name: $f" >&2; return 1; }
  done
  [ "$(entries "$LOCAL")" = "SHADOWS " ]
}

@test "SH-02 an existing shadow sbx-local/<f> is refused" {
  make_shadow other.conf
  printf 'mine\n' >"$LOCAL/other.conf"
  sbx shadow other.conf
  assert_error_hint "sbx-local/other.conf exists" \
    "edit it, or run '$RUN_HINT shadow --ack other.conf' after an update"
  [ "$(cat "$LOCAL/other.conf")" = mine ]
  [ "$(shadow_records)" = "$(record_of other.conf)" ]
}

@test "SH-02 SH-06 an untracked sbx-local/<f> is refused with the SH-06 text" {
  printf 'mine\n' >"$LOCAL/other.conf"
  sbx shadow other.conf
  assert_error_hint "sbx-local/other.conf overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow other.conf', and copy your changes back"
  [ "$(cat "$LOCAL/other.conf")" = mine ]
  [ -z "$(shadow_records)" ]
}

@test "SH-02 a leftover record and ancestor are replaced" {
  make_shadow other.conf
  rm "$LOCAL/other.conf"
  printf 'old\n' >"$LOCAL/.ancestor/other.conf"
  change_base other.conf '# newer base'
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(shadow_records)" = "$(record_of other.conf)" ]
  cmp "$LOCAL/.ancestor/other.conf" "$BASE/other.conf"
  cmp "$LOCAL/other.conf" "$BASE/other.conf"
}

@test "SH-02 CM-01 shadow works from a subfolder of the project" {
  cd "$WS/demo"
  sbx shadow other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -f "$LOCAL/other.conf" ]
  [ ! -e "$WS/demo/sbx-local" ]
}

# --- shadow --ack (SH-03) ---

@test "SH-03 --ack takes the current base file as the ancestor; the shadow stays" {
  make_shadow other.conf
  printf '# mine\n' >>"$LOCAL/other.conf"
  cp "$LOCAL/other.conf" "$TMP/mine"
  release_v9_base
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sbx shadow --ack other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "other.conf Acknowledged v9" ]
  cmp "$LOCAL/.ancestor/other.conf" "$BASE/other.conf"
  [ "$(shadow_records)" = "other.conf	$(manifest_value source)	$NEW_SHA	$(sha_of "$BASE/other.conf")" ]
  cmp "$LOCAL/other.conf" "$TMP/mine"
}

@test "SH-03 --ack of a file gone from the base makes it an extra file" {
  make_shadow acceptance.sh
  make_shadow other.conf
  remove_base acceptance.sh
  sbx shadow --ack acceptance.sh
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "acceptance.sh Extra no longer in the base
hint: remove sbx-local/acceptance.sh if you do not need it" ]
  [ "$(shadow_records | cut -f1)" = other.conf ]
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
  sbx shadow --ack other.conf
  assert_runtime_error "other.conf is not shadowed"
}

# --- stale shadows (SH-04, SH-05, ST) ---

@test "SH-04 ST-02 AC5 refuse: up lists the stale shadow and changes no container" {
  make_shadow other.conf
  make_shadow acceptance.sh
  release_v9_base
  sbx update --base --yes
  [ "$status" -eq 0 ]
  : >"$STUB_LOG"
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: stale shadow: other.conf (base changed since the shadow)"
  grep -Eq "$(stale_hint_re other.conf)" <<<"$stderr"
  [[ $stderr != *"stale shadow: acceptance.sh"* ]]
  no_change
}

@test "SH-04 a shadow whose base file was removed is stale" {
  make_shadow acceptance.sh
  remove_base acceptance.sh
  sbx up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: stale shadow: acceptance.sh (base changed since the shadow)"
  no_change
}

@test "SH-04 an edited shadow of an unchanged base is not stale" {
  make_shadow other.conf
  printf '# mine\n' >>"$LOCAL/other.conf"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *stale* ]]
  log_has 'podman create'
}

@test "ST-02 AC5 warn: up warns about the stale shadow and starts" {
  make_shadow other.conf
  change_base other.conf '# changed'
  set_key project stale_shadow warn
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "stale shadow: other.conf" "run '$RUN_HINT diff other.conf'"
  log_has 'podman create'
}

@test "ST-03 AC5 update never refuses for stale shadows and lists them" {
  make_shadow other.conf
  set_key project stale_shadow refuse
  release_v9_base
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "other.conf Stale base changed since the shadow" "run '$RUN_HINT diff other.conf'"
  [[ $output != *"stale shadows:"* ]]
}

@test "ST-01 an invalid stale_shadow dies" {
  make_shadow other.conf
  change_base other.conf '# changed'
  set_key project stale_shadow maybe
  sbx up
  assert_error_hint "stale_shadow 'maybe' is invalid" "use refuse or warn"
  no_change
}

@test "SH-05 up ignores a record whose sbx-local/<f> is missing" {
  make_shadow other.conf
  rm "$LOCAL/other.conf"
  change_base other.conf '# changed'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *stale* ]]
}

@test "SH-05 config validate warns about a record whose sbx-local/<f> is missing" {
  make_shadow other.conf
  rm "$LOCAL/other.conf"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # OUT-08: a warning status line with the matching word, not an error
  grep -Eq '^(sbx-local/)?other\.conf Missing( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(error_count)" -eq 0 ]
}

# --- untracked files in sbx-local/ (SH-06) ---

@test "SH-06 CM-09 config validate reports an untracked override" {
  cp "$BASE/other.conf" "$LOCAL/other.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/other.conf overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow other.conf', and copy your changes back"
  no_hint
}

@test "SH-06 up refuses an untracked override" {
  cp "$BASE/other.conf" "$LOCAL/other.conf"
  sbx up
  assert_error_hint "sbx-local/other.conf overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN_HINT shadow other.conf', and copy your changes back"
  no_change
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
  sbx diff other.conf
  assert_runtime_error "other.conf is not shadowed"
}

@test "DF-01 diff needs the shadow and its ancestor" {
  make_shadow other.conf
  rm "$LOCAL/.ancestor/other.conf"
  sbx diff other.conf
  assert_runtime_error "other.conf is not shadowed"
  make_shadow acceptance.sh
  rm "$LOCAL/acceptance.sh"
  sbx diff acceptance.sh
  assert_runtime_error "acceptance.sh is not shadowed"
}

@test "DF-02 DF-03 diff of an unchanged shadow prints the file and exits 0" {
  make_shadow other.conf
  sbx diff other.conf
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  printf '%s\n' "$output" | assert_file_is "$BASE/other.conf"
}

@test "DF-02 DF-03 AC6 conflicting changes print diff3 markers and exit 1" {
  ac6_conflict
  [ "$(manifest_value version)" = "dev+${NEW_SHA:0:7}" ]
  sbx diff other.conf
  [ "$status" -eq 1 ] || { echo "status $status: $stderr" >&2; return 1; }
  [[ $output == *$'<<<<<<< sbx-local/other.conf\n# local\n||||||| ancestor\n# base one\n=======\n# base two\n>>>>>>> sbx-base/other.conf\n'* ]] ||
    { echo "$output" >&2; return 1; }
}

@test "DF-03 DF-04 AC6 a clean merge after a branch update exits 0" {
  export SBXCTR_BASE_REF=dev
  base_change dev 'printf "# base\n" >>sbx-base/other.conf'
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  make_shadow other.conf
  sed -i '1s/.*/# local first line/' "$LOCAL/other.conf"
  base_change dev 'printf "# base again\n" >>sbx-base/other.conf'
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sbx diff other.conf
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
  make_shadow other.conf
  change_base other.conf '# changed'
  unset SBXCTR_GITHUB_URL
  tree_sum "$DEMO" >"$TMP/before"
  sbx diff other.conf
  [ "$status" -eq 0 ]
  output_has_line '# changed'
  tree_sum "$DEMO" | diff "$TMP/before" -
  log_lacks curl
}

# --- config validate, project part (CM-09) ---

@test "CM-09 a clean project prints the success line with mounts and shadows" {
  make_shadow other.conf
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "local files OK 0 mounts, 1 shadows"
}

@test "CM-09 BUG-17 an edited base file is an error whose fix keeps the edits" {
  edit_base other.conf '# edited'
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-base/other.conf was edited (hash differs from MANIFEST)" \
    "to keep the edits, copy the file away, run '$RUN_HINT update --base', then '$RUN_HINT shadow other.conf', and reapply them"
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
  sbx shadow other.conf
  assert_error_hint "$e" "run '$RUN_HINT update --base'"
}

@test "CM-09 O99 a line of SHADOWS that is no record is an error with its fix" {
  make_shadow other.conf
  printf 'bogus line\n' >>"$LOCAL/SHADOWS"
  local n
  n=$(wc -l <"$LOCAL/SHADOWS")
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/SHADOWS:$n: not a record: bogus line" \
    "remove the line, then run '$RUN_HINT config validate' again"
}

@test "CM-09 a record whose ancestor is missing is an error" {
  make_shadow other.conf
  rm "$LOCAL/.ancestor/other.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "SHADOWS lists other.conf, but sbx-local/.ancestor/other.conf is missing" \
    "run '$RUN_HINT shadow --ack other.conf'"
}

@test "CM-09 an ancestor that does not match its record is an error" {
  make_shadow other.conf
  printf 'x\n' >>"$LOCAL/.ancestor/other.conf"
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/.ancestor/other.conf does not match its SHADOWS hash" \
    "run '$RUN_HINT shadow --ack other.conf'"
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
  make_shadow other.conf
  change_base other.conf '# changed'
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # CM-09, OUT-10: the warning is the status line "<f> Stale"
  grep -Eq '^other\.conf Stale( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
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
  edit_base acceptance.sh '# edited'
  make_shadow other.conf
  rm "$LOCAL/.ancestor/other.conf"
  set_key project stale_shadow maybe
  sbx config validate
  [ "$status" -eq 1 ]
  [ "$(error_count)" -ge 3 ]
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
  [[ $output != *"local files OK"* ]]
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
