#!/usr/bin/env bash
# Put the "For human review" section into the body of a pull request, between two hidden markers.
# A section that is already there is replaced; the rest of the body stays as it is.
# Usage: put-section.sh <pr-url> <section.md>
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[[ $# -eq 2 ]] || die "usage: put-section.sh <pr-url> <section.md>"
url=$1 section=$2
[[ -s $section ]] || die "no section in $section"
start='<!-- human-review:start -->' end='<!-- human-review:end -->'
! grep -qF -e "$start" -e "$end" "$section" || die "the section must not hold the markers itself"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh pr view "$url" --json body --jq .body >"$work/body"
{ echo "$start"; cat "$section"; echo "$end"; } >"$work/block"

starts=$(grep -cF "$start" "$work/body" || true)
ends=$(grep -cF "$end" "$work/body" || true)
if [[ $starts -eq 1 && $ends -eq 1 ]]; then
  # Replace the old section.
  awk -v s="$start" -v e="$end" -v block="$work/block" '
    index($0, s) == 1 { while ((getline l < block) > 0) print l; skip = 1; next }
    skip && index($0, e) == 1 { skip = 0; next }
    !skip' "$work/body" >"$work/new"
elif [[ $starts -eq 0 && $ends -eq 0 ]]; then
  # Add the section at the end, above a closing "Generated with" line if there is one.
  awk -v block="$work/block" '
    { line[NR] = $0 }
    END {
      n = NR
      while (n > 0 && line[n] ~ /^[[:space:]]*$/) n--
      last = n
      if (n > 0 && line[n] ~ /Generated with/) { last = n - 1; while (last > 0 && line[last] ~ /^[[:space:]]*$/) last-- }
      for (i = 1; i <= last; i++) print line[i]
      if (last > 0) print ""
      while ((getline l < block) > 0) print l
      if (last < n) { print ""; print line[n] }
    }' "$work/body" >"$work/new"
else
  die "the body has $starts start markers and $ends end markers: fix them by hand first"
fi

gh pr edit "$url" --body-file "$work/new" >/dev/null
echo "Updated the body of $url"
