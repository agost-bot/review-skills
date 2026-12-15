#!/usr/bin/env bash
# Put the "For human review" section into the body of a pull request, between two hidden markers.
# A section that is already there is replaced; the rest of the body stays as it is, and markers in
# fenced code blocks are examples that stay as they are. The script stops if the pull request's
# head or merge base is no longer the one that the agents' review saw.
# Usage: put-section.sh <pr-url> <reviewed-head> <reviewed-merge-base> <section.md>
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[[ $# -eq 4 && -n $3 ]] || die "usage: put-section.sh <pr-url> <reviewed-head> <reviewed-merge-base> <section.md>"
url=$1 sha=$2 mbase=$3 section=$4
[[ -s $section ]] || die "no section in $section"
start='<!-- human-review:start -->' end='<!-- human-review:end -->'
! grep -qF -e "$start" -e "$end" "$section" || die "the section must not hold the markers itself"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pr=$(gh pr view "$url" --json headRefOid,baseRefOid,body)
check_reviewed "$url" "$sha" "$mbase" "$pr" >/dev/null
jq -j .body <<<"$pr" | tr -d '\r' | sed -e '$a\' >"$work/body"
{ echo "$start"; sed -e '$a\' "$section"; echo "$end"; } >"$work/block"
export HR_BLOCK=$work/block # awk reads the path from the environment, which keeps its backslashes

# marks <file>: the markers outside fenced code blocks, one per line: S or E, the line number, and
# 1 if the marker is the whole line; then U if a fenced code block is never closed. An opening
# fence may follow a list marker or a quote's ">". A closing fence may follow only spaces and as
# many ">" as the opening fence, and is indented at most 3 columns within the list item or quote
# that holds the opening fence, or at most as far as the opening fence. A tab counts as 4 columns.
marks() {
  awk -v s="$start" -v e="$end" '
    { l = $0; gsub(/\t/, "    ", l) }
    fc == "" {
      match(l, /^([[:space:]>]|[-*+][[:space:]]|[0-9]+[.)][[:space:]])*/); col = RLENGTH; rest = substr(l, col + 1)
      if (match(rest, /^(```+|~~~+)/)) {
        fc = substr(rest, 1, 1); fn = RLENGTH; pre = substr(l, 1, col); fq = gsub(/>/, ">", pre)
        sub(/[[:space:]]+$/, "", pre); w = length(pre) + (pre != "") # the list item or quote
        fmax = w + 3 > col ? w + 3 : col; next
      }
    }
    fc != "" {
      match(l, /^[[:space:]>]*/); col = RLENGTH; rest = substr(l, col + 1); sub(/[[:space:]]+$/, "", rest)
      pre = substr(l, 1, col); q = gsub(/>/, ">", pre)
      if (col <= fmax && q == fq && rest ~ ("^" fc "+$") && length(rest) >= fn) fc = ""
      next
    }
    index($0, s) { print "S", NR, ($0 == s) }
    index($0, e) { print "E", NR, ($0 == e) }
    END { if (fc != "") print "U" }' "$1"
}
marks "$work/body" >"$work/marks"
! grep -q '^U' "$work/marks" || die "a fenced code block in the body is never closed: close it by hand first"
s_line=$(awk '$1 == "S" { print $2 }' "$work/marks" | paste -sd' ')
e_line=$(awk '$1 == "E" { print $2 }' "$work/marks" | paste -sd' ')

if [[ ! -s $work/marks ]]; then
  # Add the section at the end, above a closing "Generated with [...](...)" line if there is one.
  awk '
    { line[NR] = $0 }
    END {
      n = NR
      while (n > 0 && line[n] ~ /^[[:space:]]*$/) n--
      last = n
      if (n > 0 && line[n] ~ /^[^[:alnum:]]*Generated with \[[^]]*\]\([^)]*\)[[:space:]]*$/) {
        last = n - 1; while (last > 0 && line[last] ~ /^[[:space:]]*$/) last--
      }
      for (i = 1; i <= last; i++) print line[i]
      if (last > 0) print ""
      while ((r = (getline l < ENVIRON["HR_BLOCK"])) > 0) print l
      if (r < 0) exit 2
      if (last < n) { print ""; print line[n] }
    }' "$work/body" >"$work/new" || die "cannot read the section's copy in $work"
elif [[ $s_line =~ ^[0-9]+$ && $e_line =~ ^[0-9]+$ && $s_line -lt $e_line && -z $(awk '$3 != 1' "$work/marks") ]]; then
  # Replace the old section, markers included.
  awk -v s="$s_line" -v e="$e_line" '
    NR == s { while ((r = (getline l < ENVIRON["HR_BLOCK"])) > 0) print l; if (r < 0) exit 2 }
    NR < s || NR > e' "$work/body" >"$work/new" || die "cannot read the section's copy in $work"
else
  die "outside code blocks, the markers in the body are not one start line and one later end line, each a whole line: fix them by hand first"
fi

# The new body must hold the section once, outside code blocks, and close every code block.
[[ $(marks "$work/new" | awk '{ print $1 $3 }' | paste -sd' ') == "S1 E1" ]] ||
  die "with the section, the body would not have one section outside code blocks: check the section for a code block that is never closed"
gh pr edit "$url" --body-file "$work/new" >/dev/null
echo "Updated the body of $url"
