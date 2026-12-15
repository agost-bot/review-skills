# Sourced by the Codex scripts of this skill.

die() { echo "$(basename "$0"): $*" >&2; exit 1; }

# check_reviewed <pr-url> <reviewed-head> <reviewed-merge-base> <pr-json>: stop unless the pull
# request, as <pr-json> from 'gh pr view --json headRefOid,baseRefOid' shows it, still has the head
# and the merge base that the agents' review saw, and has not changed while the merge base was
# being found. Print its merge base. An empty <reviewed-merge-base> checks only the head.
check_reviewed() {
  local url=$1 sha=$2 mbase=$3 pr=$4 host repo head base mb
  [[ $url =~ ^https://([^/]+)/([^/]+/[^/]+)/pull/([0-9]+)$ ]] || die "not a pull request URL: $url"
  host=${BASH_REMATCH[1]} repo=${BASH_REMATCH[2]}
  [[ ${#sha} -ge 7 && ( -z $mbase || ${#mbase} -ge 7 ) ]] || die "give SHAs of 7 characters or more"
  head=$(jq -r .headRefOid <<<"$pr") base=$(jq -r .baseRefOid <<<"$pr")
  [[ $head == "$sha"* ]] ||
    die "the pull request's head is $head, not $sha: the new commits have had no agents' review"
  mb=$(gh api --hostname "$host" "repos/$repo/compare/$base...$head" --jq .merge_base_commit.sha)
  [[ $(gh pr view "$url" --json headRefOid,baseRefOid --jq '"\(.headRefOid) \(.baseRefOid)"') == "$head $base" ]] ||
    die "the pull request's head or base changed during the check: run it again"
  [[ -z $mbase || $mb == "$mbase"* ]] ||
    die "the pull request's merge base is $mb, not $mbase: a new base brought in changes that the agents' review did not see"
  echo "$mb"
}

# Print Codex's most capable model, picked as codex-pr-review picks it.
codex_model() {
  local model
  model=$(codex debug models | jq -r '
    [.models[] | select(.visibility == "list" and (.description | test("most capable"; "i")))]
    | sort_by(.priority) | .[0].slug // empty')
  [[ -n $model ]] || die "no model in 'codex debug models' is described as the most capable. Codex is probably outdated: ask the user to run 'codex update'"
  echo "$model"
}
