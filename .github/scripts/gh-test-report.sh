#!/usr/bin/env bash
# Build the gh-test PR comment from all cell results (spec G6).
# Prints Markdown on stdout and the overall state to the --state file.
set -euo pipefail

usage() {
  echo "usage: gh-test-report.sh --results <dir> --cells \"<ids>\" --pr <n>" \
    "--sha <sha> --trigger <text> --run-url <url> --state <file>" \
    "[--running]" >&2
  exit 2
}

results="" cells="" pr="" sha="" trigger="" run_url="" state="" running=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --running) running=true; shift ;;
    --results | --cells | --pr | --sha | --trigger | --run-url | --state)
      [[ $# -ge 2 ]] || usage
      case "$1" in
        --results) results=$2 ;;
        --cells) cells=$2 ;;
        --pr) pr=$2 ;;
        --sha) sha=$2 ;;
        --trigger) trigger=$2 ;;
        --run-url) run_url=$2 ;;
        --state) state=$2 ;;
      esac
      shift 2
      ;;
    *) usage ;;
  esac
done
[[ -n "$cells" && -n "$pr" && -n "$sha" && -n "$state" ]] || usage
$running || [[ -n "$results" ]] || usage

set -f
read -r -a ids <<<"$cells"
short=${sha:0:7}

# Entities in variables: a bare & in a replacement is special in bash 5.2
lt='&lt;' gt='&gt;'

# One line, no pipe or angle brackets, cut to 200 characters
clean() {
  local s=${1//$'\r'/}
  s=${s//$'\n'/ }
  s=${s:0:200}
  s=${s//|/\\|}
  s=${s//</"$lt"}
  s=${s//>/"$gt"}
  printf '%s' "$s"
}

# Untrusted text in a code span, so links, images, and mentions stay inert
code() {
  local s bt='`' sq="'"
  s=$(clean "$1")
  printf '%s%s%s' "$bt" "${s//"$bt"/"$sq"}" "$bt"
}

echo "<!-- gh-test-report -->"

if $running; then
  echo "pending" >"$state"
  echo "## gh-test running"
  echo
  echo "Testing \`$short\` (PR #$pr) on: ${ids[*]}"
  echo
  echo "State: pending – [run]($run_url)"
  exit 0
fi

# Read one key from a meta file without sourcing it (first match wins)
meta_get() {
  local file=$1 key=$2 line
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$key="* ]]; then
      printf '%s' "${line#"$key="}"
      return 0
    fi
  done <"$file"
}

echo "## gh-test results"
echo
echo "\`$short\` – trigger: $(clean "$trigger") – [run]($run_url)"
echo
echo "| cell | status | tests | failed | skipped | e2e |"
echo "|---|---|---|---|---|---|"

overall=success
details=""
versions=""
for id in "${ids[@]}"; do
  slug=${id//:/-}
  dir=""
  # Slugs outside the plain set never touch the file system
  if [[ "$slug" =~ ^[a-z0-9-]{1,64}$ ]]; then dir=$results/$slug; fi
  meta=$dir/meta
  [[ -n "$dir" && -f "$meta" ]] || meta=""

  status="no result" tests="-" failed="-" skipped="-" e2e="-"
  if [[ -n "$meta" ]]; then
    raw=$(meta_get "$meta" status)
    case "$raw" in
      pass) status=pass ;;
      fail) status=fail ;;
      not-implemented) status="not implemented" ;;
      *) status=error ;;
    esac
    tests=$(clean "$(meta_get "$meta" tests)")
    failed=$(clean "$(meta_get "$meta" failed)")
    skipped=$(clean "$(meta_get "$meta" skipped)")
    e2e=$(clean "$(meta_get "$meta" e2e)")
    : "${tests:=-}" "${failed:=-}" "${skipped:=-}" "${e2e:=-}"
    # A column that does not apply to the cell kind shows an en dash
    case "$(meta_get "$meta" kind)" in
      unit) e2e="–" ;;
      e2e) tests="–" failed="–" skipped="–" ;;
    esac
  fi
  case "$status" in
    pass | "not implemented") ;;
    *) overall=failure ;;
  esac
  echo "| $(clean "$id") | $status | $tests | $failed | $skipped | $e2e |"

  # Failing test names from the TAP file, whatever the cell status
  if [[ -n "$dir" && -f "$dir/bats.tap" ]]; then
    count=0 block=""
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" =~ ^not\ ok\ [0-9]+\ (.*)$ ]]; then
        count=$((count + 1))
        if [[ $count -le 20 ]]; then
          block+="- $(code "${BASH_REMATCH[1]}")"$'\n'
        fi
      fi
    done <"$dir/bats.tap"
    if [[ $count -gt 20 ]]; then
      block+="- and $((count - 20)) more"$'\n'
    fi
    if [[ $count -gt 0 ]]; then
      details+=$'\n'"<details><summary>$(clean "$id"): failing tests</summary>"
      details+=$'\n\n'"$block"$'\n'"</details>"$'\n'
    fi
  fi

  # Tool versions of the cell
  if [[ -n "$meta" ]]; then
    vblock=""
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == version.*=* ]]; then
        key=${line%%=*}
        vblock+="  - $(code "${key#version.}"): $(code "${line#*=}")"$'\n'
      fi
    done <"$meta"
    versions+="- $(clean "$id")"$'\n'"$vblock"
  fi
done

printf '%s' "$details"
echo
echo "<details><summary>tool versions</summary>"
echo
printf '%s' "$versions"
echo
echo "</details>"

echo "$overall" >"$state"
