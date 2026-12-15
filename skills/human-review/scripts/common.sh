# Sourced by the Codex scripts of this skill.

die() { echo "$(basename "$0"): $*" >&2; exit 1; }

# Print Codex's most capable model, picked as codex-pr-review picks it.
codex_model() {
  local model
  model=$(codex debug models | jq -r '
    [.models[] | select(.visibility == "list" and (.description | test("most capable"; "i")))]
    | sort_by(.priority) | .[0].slug // empty')
  [[ -n $model ]] || die "no model in 'codex debug models' is described as the most capable. Codex is probably outdated: ask the user to run 'codex update'"
  echo "$model"
}
