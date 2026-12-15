#!/usr/bin/env bash
# Check that the pull request still has the head and the merge base that the agents' review saw,
# and print its merge base. Without <reviewed-merge-base>, check only the head.
# Usage: check-reviewed.sh <pr-url> <reviewed-head> [<reviewed-merge-base>]
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[[ $# -eq 2 || $# -eq 3 ]] || die "usage: check-reviewed.sh <pr-url> <reviewed-head> [<reviewed-merge-base>]"
pr=$(gh pr view "$1" --json headRefOid,baseRefOid)
mb=$(check_reviewed "$1" "$2" "${3:-}" "$pr")
echo "Merge base: $mb"
