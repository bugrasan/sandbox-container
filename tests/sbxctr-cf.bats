#!/usr/bin/env bats
# Tests of sbxctr.sh v5-toml cf (spec v2 sections 5, 6, and 7.4; TOML config
# spec S1 and S4): check, show,
# local, mounts, and the mount entry validation; no container engine needed
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup() {
  setup_fixture
}

# --- cf check ---

@test "cf check: the seeded templates are OK with 0 mounts and no warning" {
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
  [[ "$output" != *warning* ]]
}

@test "cf check: counts the enabled mounts" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude >"$MOUNTS_FILE.tmp"
  uncommented "$MOUNTS_FILE.tmp" .copilot >"$MOUNTS_FILE"
  rm "$MOUNTS_FILE.tmp"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (2 mounts)"
}

@test "cf check: a missing local file exits 1 with the cf local hint" {
  local f
  for f in squid.conf compose.mounts.yaml; do
    seed_local
    rm "$LOCAL/$f"
    run "$SCRIPT" cf check
    [ "$status" -eq 1 ]
    [[ "$output" == *"local/$f"* && "$output" == *"cf local"* ]]
    [[ "$output" != *"local files OK"* ]]
    [ ! -e "$LOCAL/$f" ]
  done
}

@test "cf check: a local file without the version line is outdated" {
  sed -i 1d "$SQUID_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf; see './sbxctr.sh cf local --diff'"* ]]
  [[ "$output" != *"compose.mounts.yaml is older"* ]]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "cf check: a local file with a lower version is outdated" {
  sed -i '1s/.*/# sbxctr-template: 0/' "$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/compose.mounts.yaml is older than templates/compose.mounts.yaml; see './sbxctr.sh cf local --diff'"* ]]
  [[ "$output" != *"squid.conf is older"* ]]
}

@test "cf check: a local file with a higher version is not outdated" {
  sed -i '1s/.*/# sbxctr-template: 99/' "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" != *"older than"* ]]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "cf check: a malformed version line counts as missing" {
  sed -i '1s/.*/# sbxctr-template: 1 extra/' "$SQUID_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf"* ]]
}

# --- mount entry validation (through cf check) ---

@test "validation: entry with a .. component exits 1" {
  mkdir "$DEMO/mounts/a" "$DEMO/mounts/b"
  write_mounts_file a/../b
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"a/../b"* ]]
  [[ "$output" != *"local files OK"* ]]
}

@test "validation: absolute source or target exits 1" {
  mkdir "$DEMO/mounts/a"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mounts/a:/home/vscode//abs"\n'
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"/abs"* ]]
}

@test "validation: a backslash in a source exits 1" {
  mkdir "$DEMO/mounts/a"
  write_mounts_file 'a\b'
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*'a\b'* ]]
}

@test "validation: missing source exits 1" {
  write_mounts_file .nope
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"source missing"*".nope"* ]]
}

@test "validation: symlink source exits 1" {
  mkdir "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/link"
  write_mounts_file link
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"symlink"* ]]
}

@test "validation: a symlinked parent of a source exits 1" {
  mkdir -p "$TMP/elsewhere/uv"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/.cache"
  write_mounts_file .cache/uv
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"mounts/.cache"*"symlink"* ]]
}

@test "validation: nested sources exit 1" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*nested* ]]
}

@test "validation: duplicate source exits 1" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude .claude
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: duplicate source '.claude'"* ]]
}

@test "validation: all errors are reported before exit 1" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .nope1 .claude .claude .nope2
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"source missing: mounts/.nope1"* ]]
  [[ "$output" == *"source missing: mounts/.nope2"* ]]
  [[ "$output" == *"duplicate source '.claude'"* ]]
}

@test "validation: commented entries are ignored" {
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    commented_entry .nope
    commented_entry .nope
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* && "$output" != *error* ]]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "validation: unchecked line warns and exits 0" {
  mkdir "$DEMO/mounts/.claude"
  {
    template_version_line
    printf 'services:\n  agent:\n    environment:\n    volumes:\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" == *"sbxctr.sh: warning: "*"compose.mounts.yaml:4: line not checked: "*"environment:"* ]]
  output_has_line "sbxctr.sh: local files OK (1 mounts)"
}

@test "validation: mode :ro,z and a trailing comment are checked entries" {
  mkdir "$DEMO/mounts/.cache" "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '      - "../mounts/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mounts/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" != *"not checked"* ]]
  output_has_line "sbxctr.sh: local files OK (2 mounts)"
}

@test "validation: mode :xx exits 1" {
  mkdir "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' "$(template_version_line)" \
    '      - "../mounts/.claude:/home/vscode/.claude:xx"' >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: invalid mode ':xx'"* ]]
}

@test "validation: unquoted entry with a comment keeps its plain target" {
  mkdir "$DEMO/mounts/a" "$DEMO/mounts/b"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - ../mounts/a:/home/vscode/x  # note\n'
    entry b x
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: duplicate target 'x'"* ]]
}

@test "validation: loose line with a duplicate target exits 1" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/other"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - type: bind\n        source: ../mounts/other\n'
    printf '        target: /home/vscode/.claude\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"line not checked: "*"target: /home/vscode/.claude"* ]]
  [[ "$output" == *"sbxctr.sh: error: duplicate target '.claude'"* ]]
}

@test "validation: loose line with a nested target exits 1" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mounts/.cache/uv:/home/vscode/.cache/uv:bad mode"\n'
    entry .cache
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: nested targets"* ]]
}

# --- cf show ---

@test "cf show: prints name, folders, local files, and the mount list" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  grep -Eq '^name:[[:space:]]+demo$' <<<"$output"
  grep -Eq "^project:[[:space:]]+$DEMO\$" <<<"$output"
  grep -Eq "^repo:[[:space:]]+$DEMO/demo -> /workspaces/demo\$" <<<"$output"
  grep -Eq "^worktrees:[[:space:]]+$DEMO/worktrees -> /workspaces/worktrees\$" <<<"$output"
  grep -Eq '^squid\.conf:[[:space:]]+local/squid\.conf$' <<<"$output"
  grep -Eq '^mounts file:[[:space:]]+local/compose\.mounts\.yaml$' <<<"$output"
  output_has_line "mounts:"
  output_has_line "  ../mounts/.claude -> /home/vscode/.claude"
}

@test "cf show: names the sbxctr.conf project file and ignores .sbxctr" {
  printf 'code_dir=/nowhere\n' >"$DEMO/.sbxctr"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  [[ "$output" == *"$DEMO/sbxctr.conf"* ]]
  [[ "$output" != *".sbxctr"* ]]
  grep -Eq "^project:[[:space:]]+$DEMO\$" <<<"$output"
}

@test "cf check: a TOML config warning prints once" {
  printf '[general]\nruntime = podman\n' >"$DEMO/sbxctr.conf"
  run --separate-stderr "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [ "$(grep -c "sbxctr.conf:2: value must be quoted" <<<"$stderr")" -eq 1 ]
}

@test "cf show: marks a missing repo folder only" {
  rmdir "$DEMO/demo"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  grep -Eq '^repo: .*\[missing\]' <<<"$output"
  run grep -Eq '^worktrees: .*\[missing\]' <<<"$output"
  [ "$status" -eq 1 ]
}

@test "cf show: marks missing local files and creates nothing" {
  rm "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  grep -Eq '^squid\.conf:[[:space:]]+local/squid\.conf.*\[missing\]' <<<"$output"
  grep -Eq '^mounts file:[[:space:]]+local/compose\.mounts\.yaml.*\[missing\]' <<<"$output"
  [ ! -e "$SQUID_FILE" ]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "cf show: marks outdated local files" {
  sed -i 1d "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  grep -Eq '^squid\.conf:[[:space:]]+local/squid\.conf.*\[outdated\]' <<<"$output"
  grep -Eq '^mounts file:[[:space:]]+local/compose\.mounts\.yaml.*\[outdated\]' <<<"$output"
}

@test "cf show: reports validation problems as warnings on stderr, exit 0" {
  write_mounts_file .nope
  run --separate-stderr "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  output_has_line "  ../mounts/.nope -> /home/vscode/.nope"
  [[ "$stderr" == *"sbxctr.sh: warning: "*"source missing"* ]]
  [[ "$output" != *"source missing"* ]]
}

@test "cf show: writes nothing" {
  mkdir "$DEMO/mounts/.claude"
  local before
  before=$(tree_sum "$SBX")
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  [[ "$output" == *"name:"* ]]
  [ "$(tree_sum "$SBX")" = "$before" ]
}

# --- cf local ---

@test "cf local: creates missing local files from the templates" {
  rm "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" cf local
  [ "$status" -eq 0 ]
  output_has_line "created local/squid.conf"
  output_has_line "created local/compose.mounts.yaml"
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "cf local: keeps existing files and creates only the missing one" {
  echo '# mine' >>"$SQUID_FILE"
  rm "$MOUNTS_FILE"
  local before
  before=$(checksum "$SQUID_FILE")
  run "$SCRIPT" cf local
  [ "$status" -eq 0 ]
  output_has_line "kept local/squid.conf"
  output_has_line "created local/compose.mounts.yaml"
  [ "$(checksum "$SQUID_FILE")" = "$before" ]
  [ -z "$(find "$LOCAL" -name '*.bak*')" ]
}

@test "cf local: warns about an outdated kept file" {
  sed -i 1d "$SQUID_FILE"
  run "$SCRIPT" cf local
  [ "$status" -eq 0 ]
  output_has_line "kept local/squid.conf"
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf"* ]]
  [[ "$output" != *"compose.mounts.yaml is older"* ]]
}

@test "cf local --force: overwrites and saves the old file with a timestamp" {
  echo '# mine' >>"$SQUID_FILE"
  cp "$SQUID_FILE" "$TMP/old.conf"
  echo older >"$SQUID_FILE.bak"
  run "$SCRIPT" cf local --force
  [ "$status" -eq 0 ]
  local bak
  bak=$(backup_of "$SQUID_FILE")
  output_has_line "saved local/${bak##*/}"
  cmp "$TMP/old.conf" "$bak"
  [ "$(cat "$SQUID_FILE.bak")" = older ]
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "cf local --force: two runs in the same second keep both backups" {
  stub_date 20260101T000000Z
  echo '# one' >>"$SQUID_FILE"
  run "$SCRIPT" cf local --force
  [ "$status" -eq 0 ]
  output_has_line "saved local/squid.conf.bak-20260101T000000Z"
  echo '# two' >>"$SQUID_FILE"
  run "$SCRIPT" cf local --force
  [ "$status" -eq 0 ]
  output_has_line "saved local/squid.conf.bak-20260101T000000Z-1"
  [ "$(tail -n 1 "$SQUID_FILE.bak-20260101T000000Z")" = '# one' ]
  [ "$(tail -n 1 "$SQUID_FILE.bak-20260101T000000Z-1")" = '# two' ]
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
}

@test "cf local --diff: shows template vs. local and writes nothing" {
  echo 'acl mine dstdomain -n .mine.example' >>"$SQUID_FILE"
  rm "$MOUNTS_FILE"
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" cf local --diff
  [ "$status" -eq 0 ]
  output_has_line "--- a/templates/squid.conf"
  output_has_line "+++ b/local/squid.conf"
  output_has_line "+acl mine dstdomain -n .mine.example"
  output_has_line "--- a/templates/compose.mounts.yaml"
  output_has_line "+++ b/local/compose.mounts.yaml"
  output_has_line "-services:"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "cf local --force --diff: same as --diff, writes nothing" {
  echo '# mine' >>"$SQUID_FILE"
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" cf local --force --diff
  [ "$status" -eq 0 ]
  output_has_line "+# mine"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "cf local: unknown option exits 2 and writes nothing" {
  rm "$SQUID_FILE"
  run "$SCRIPT" cf local --bogus
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$SQUID_FILE" ]
}

# --- cf mounts: default and --force ---

@test "cf mounts: uncomments a template line and appends new entries in order" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.foo" "$DEMO/mounts/.bar"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  {
    uncommented "$TEMPLATES/compose.mounts.yaml" .claude
    entry .bar
    entry .foo
  } | assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts: a matching line needs the same source, not a prefix" {
  rm "$MOUNTS_FILE"
  echo '{}' >"$DEMO/mounts/.claude.json"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude.json |
    assert_file_is "$MOUNTS_FILE"
  file_has_line "$MOUNTS_FILE" "$(commented_entry .claude)"
}

@test "cf mounts: without candidates writes the template" {
  rm "$MOUNTS_FILE"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "cf mounts: an existing file without a flag exits 1" {
  mkdir "$DEMO/mounts/.claude"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts
  [ "$status" -eq 1 ]
  [[ "$output" == *--update* && "$output" == *--force* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --force: rewrites the file and saves the old one with a timestamp" {
  mkdir "$DEMO/mounts/.claude"
  printf '# old\nservices:\n  agent:\n    volumes: []\n' >"$MOUNTS_FILE"
  cp "$MOUNTS_FILE" "$TMP/old.yaml"
  stub_date 20260101T000000Z
  touch "$MOUNTS_FILE.bak-20260101T000000Z"
  run "$SCRIPT" cf mounts --force
  [ "$status" -eq 0 ]
  output_has_line "saved local/compose.mounts.yaml.bak-20260101T000000Z-1"
  [ ! -s "$MOUNTS_FILE.bak-20260101T000000Z" ]
  cmp "$TMP/old.yaml" "$MOUNTS_FILE.bak-20260101T000000Z-1"
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude |
    assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --force: with --update exits 2" {
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --force --update
  [ "$status" -eq 2 ]
  assert_usage
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts: unknown option prints usage and exits 2" {
  rm "$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --bogus
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$MOUNTS_FILE" ]
}

@test "cf mounts: skips a symlink and a name with ':' with a warning" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude" "$TMP/elsewhere" "$DEMO/mounts/a:b"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/link"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  [[ "$output" == *warning*link* ]]
  [[ "$output" == *warning*a:b* ]]
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude |
    assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts: a missing mounts/ folder warns and adds nothing" {
  rm "$MOUNTS_FILE"
  rmdir "$DEMO/mounts"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  [[ "$output" == *warning*mounts/* ]]
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

# --- cf mounts: nested template examples ---

# Template with the .cache/uv and .config/gh lines enabled
nested_enabled() {
  uncommented "$TEMPLATES/compose.mounts.yaml" .cache/uv >"$TMP/step.yaml"
  uncommented "$TMP/step.yaml" .config/gh
}

@test "cf mounts: enables the deeper template lines .config/gh and .cache/uv" {
  rm "$MOUNTS_FILE"
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.cache/uv"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  output_has_line "enabled: .config/gh"
  output_has_line "enabled: .cache/uv"
  [[ "$output" != *added:* ]]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
  file_has_line "$MOUNTS_FILE" '      - "../mounts/.config/gh:/home/vscode/.config/gh:ro"'
  file_lacks "$MOUNTS_FILE" '../mounts/.config:'
  file_lacks "$MOUNTS_FILE" '../mounts/.cache:'
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (2 mounts)"
}

@test "cf mounts: a folder without the template's deeper path is skipped" {
  rm "$MOUNTS_FILE"
  mkdir -p "$DEMO/mounts/.cache/pip"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: skipping .cache: the template lists only deeper paths (.cache/uv)"* ]]
  [[ "$output" != *added:* && "$output" != *enabled:* ]]
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "cf mounts --force: enables the deeper template lines" {
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.cache/uv"
  run "$SCRIPT" cf mounts --force
  [ "$status" -eq 0 ]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --update: enables the deeper lines, skips .cache without uv" {
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.cache"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  output_has_line "enabled: .config/gh"
  [[ "$output" == *"warning: skipping .cache: the template lists only deeper paths (.cache/uv)"* ]]
  [[ "$output" != *added:* ]]
  uncommented "$TEMPLATES/compose.mounts.yaml" .config/gh |
    assert_file_is "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.cache/uv"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  output_has_line "enabled: .cache/uv"
  nested_enabled | assert_file_is "$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" != *enabled:* && "$output" != *added:* ]]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
}

# --- cf mounts --update ---

# User file: comments, a manual nested entry, and an entry whose source is gone
update_fixture() {
  mkdir -p "$DEMO/mounts/.claude" "$DEMO/mounts/.cache/uv" "$DEMO/mounts/.copilot"
  {
    template_version_line
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    printf '# end\n'
  } >"$MOUNTS_FILE"
}

@test "cf mounts --update: disables a gone source and adds a new one" {
  update_fixture
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled: .gone"* ]]
  [[ "$output" == *"added: .copilot"* ]]
  [[ "$output" != *"added: .cache"* ]]
  {
    template_version_line
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    commented_entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --update: re-enables a disabled entry when its source is back" {
  update_fixture
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  file_has_line "$MOUNTS_FILE" "$(commented_entry .gone)"
  mkdir "$DEMO/mounts/.gone"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"enabled: .gone"* ]]
  [[ "$output" != *"added:"* ]]
  {
    template_version_line
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --update: enables template lines and appends after them" {
  mkdir "$DEMO/mounts/.copilot" "$DEMO/mounts/.foo"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"enabled: .copilot"* ]]
  [[ "$output" == *"added: .foo"* ]]
  {
    uncommented "$TEMPLATES/compose.mounts.yaml" .copilot
    entry .foo
  } | assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --update: keeps an entry with a comment or a mode" {
  mkdir "$DEMO/mounts/.cache" "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '      - "../mounts/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mounts/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* && "$output" != *disabled:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --update: disables an entry with a mode in place" {
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' \
    "$(template_version_line)" \
    '    - "../mounts/.x:/home/vscode/.x:ro"  # keep' >"$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled: .x"* ]]
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' \
    "$(template_version_line)" \
    '    # - "../mounts/.x:/home/vscode/.x:ro"  # keep' |
    assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --update: new lines use the indentation of entry lines" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.foo"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' \
    "$(template_version_line)" \
    '        # - "../mounts/.claude:/home/vscode/.claude"' >"$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '        - "../mounts/.claude:/home/vscode/.claude"' \
    '        - "../mounts/.foo:/home/vscode/.foo"' |
    assert_file_is "$MOUNTS_FILE"
}

@test "cf mounts --update: a loose line covers its source and its parent" {
  mkdir -p "$DEMO/mounts/.claude" "$DEMO/mounts/.cache/uv"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '      - "../mounts/.cache/uv:/home/vscode/.cache/uv:bad mode"' \
    '      - {type: bind, source: ../mounts/.claude, target: /home/vscode/.claude}' \
    >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"line not checked"* ]]
  [[ "$output" != *added:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --update: fills an empty volumes: [] list" {
  mkdir "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes: []\n' "$(template_version_line)" \
    >"$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"added: .claude"* ]]
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    entry .claude
  } | assert_file_is "$MOUNTS_FILE"
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (1 mounts)"
}

@test "cf mounts --update: without the file exits 1" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"compose.mounts.yaml"* ]]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "cf mounts --update: file without volumes: list exits 1" {
  mkdir "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"volumes:"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --update: validates the result and exits 1 on errors" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*nested* ]]
  file_has_line "$MOUNTS_FILE" "$(entry .cache/uv)"
}

# --- cf mounts --diff ---

@test "cf mounts --diff --update: shows the merge and writes nothing" {
  update_fixture
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  output_has_line "-$(entry .gone)"
  output_has_line "+$(commented_entry .gone)"
  output_has_line "--- a/local/compose.mounts.yaml"
  output_has_line "+++ b/local/compose.mounts.yaml"
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --diff: shows the --force result and writes nothing" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  write_mounts_file .claude
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" cf mounts --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  output_has_line "+# Modes: ro, rw, z, Z (comma-separated); sources may hold credentials"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "cf mounts --diff: does not create a missing file" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" cf mounts --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .claude)"
  [ ! -e "$MOUNTS_FILE" ]
}
