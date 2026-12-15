#!/usr/bin/env bash
# Put the "For human review" section into the body of a pull request, between two hidden markers.
# A section that is already there is replaced; the rest of the body stays as it is. The script
# stops if the pull request's head is no longer the commit that the section was written for.
# Usage: put-section.sh <pr-url> <head-sha> <section.md>
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[[ $# -eq 3 ]] || die "usage: put-section.sh <pr-url> <head-sha> <section.md>"
url=$1 sha=$2 section=$3
[[ -s $section ]] || die "no section in $section"
start='<!-- human-review:start -->' end='<!-- human-review:end -->'
! grep -qF -e "$start" -e "$end" "$section" || die "the section must not hold the markers itself"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pr=$(gh pr view "$url" --json headRefOid,body)
head=$(jq -r .headRefOid <<<"$pr")
[[ $head == "$sha"* && ${#sha} -ge 7 ]] ||
  die "the pull request's head is $head, not $sha: the section is about an older commit"
jq -j .body <<<"$pr" | tr -d '\r' | sed -e '$a\' >"$work/body"
{ echo "$start"; sed -e '$a\' "$section"; echo "$end"; } >"$work/block"

# Each marker must be a whole line of its own, once, with the start before the end.
lines() { grep -nF -e "$1" "$work/body" | cut -d: -f1 || true; }
whole() { grep -nxF -e "$1" "$work/body" | cut -d: -f1 || true; }
s_any=$(lines "$start") e_any=$(lines "$end") s_line=$(whole "$start") e_line=$(whole "$end")
if [[ -z $s_any && -z $e_any ]]; then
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
elif [[ $s_any == "$s_line" && $e_any == "$e_line" && $s_line =~ ^[0-9]+$ && $e_line =~ ^[0-9]+$ &&
        $s_line -lt $e_line ]]; then
  # Replace the old section, markers included.
  awk -v s="$s_line" -v e="$e_line" -v block="$work/block" '
    NR == s { while ((getline l < block) > 0) print l }
    NR < s || NR > e' "$work/body" >"$work/new"
else
  die "the markers in the body are not one start line and one later end line, each a whole line: fix them by hand first"
fi

gh pr edit "$url" --body-file "$work/new" >/dev/null
echo "Updated the body of $url"
