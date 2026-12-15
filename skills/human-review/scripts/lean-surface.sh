#!/usr/bin/env bash
# Usage, from the root of a Lake project (the directory with the lakefile):
#   lean-surface.sh <base-commit> <table.tsv>                      # the project has comparator.json
#   lean-surface.sh <base-commit> <table.tsv> <module> <theorem>...
#
# Shows which main theorems mean something different at HEAD than at <base-commit>. A theorem
# means what its statement says, and the statement means what every declaration it mentions
# means, to the end: the trusted surface. For each main theorem this script prints the
# declarations of its trusted surface that the diff from <base-commit> to HEAD touches, and the
# axioms it depends on beyond propext, Classical.choice and Quot.sound.
#
# With comparator.json, the main theorems are its theorem_names: the surface comes from its
# challenge_module and the axioms from its solution_module. The script also prints the changes to
# theorem_names and permitted_axioms. Without comparator.json, give the module that declares the
# main theorems and their full names.
#
# <table.tsv> gets every declaration of every surface, one per line:
#   theorem, kind, name, file, first line, last line, changed (yes, no or unknown)
set -euo pipefail

die() { echo "lean-surface.sh: $*" >&2; exit 1; }

[[ $# -eq 2 || $# -ge 4 ]] || die "usage: lean-surface.sh <base-commit> <table.tsv> [<module> <theorem>...]"
base=$1 table=$2
shift 2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

[[ -f lakefile.toml || -f lakefile.lean ]] || die "run this from the root of a Lake project"
top=$(git rev-parse --show-toplevel)
prefix=$(git rev-parse --show-prefix)
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "unknown commit: $base"
changes=$(git -C "$top" status --porcelain --untracked-files=normal --ignore-submodules=none) ||
  die "git status failed"
[[ -z $changes ]] || die "commit or remove these changes first, so that the build is HEAD:
$changes"

if [[ $# -eq 0 ]]; then
  [[ -f comparator.json ]] || die "no comparator.json here: give the module and the theorems"
  surface_module=$(jq -er .challenge_module comparator.json)
  axiom_module=$(jq -er .solution_module comparator.json)
  mapfile -t theorems < <(jq -er '.theorem_names[]' comparator.json)
  old=$(git show "$base:${prefix}comparator.json" 2>/dev/null || echo '{}')
  echo "Changes to comparator.json since $base:"
  jq -nr --argjson old "$old" --slurpfile new comparator.json '
    def d(f; what): (($new[0] | f // []) - ($old | f // []))[] as $x | "  added \(what): \($x)",
                    (($old | f // []) - ($new[0] | f // []))[] as $x | "  removed \(what): \($x)";
    [d(.theorem_names; "main theorem"), d(.permitted_axioms; "permitted axiom"),
     (if $old.challenge_module != $new[0].challenge_module or
         $old.solution_module != $new[0].solution_module
      then "  changed modules: \($old.challenge_module) and \($old.solution_module) became \($new[0].challenge_module) and \($new[0].solution_module)"
      else empty end)] | if length == 0 then "  none" else .[] end'
  echo
else
  surface_module=$1 axiom_module=$1
  shift
  theorems=("$@")
fi

build_log=$(lake build "+$surface_module:olean" "+$axiom_module:olean" 2>&1) || die "lake build failed:
$build_log"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# probe <module> <command>: run the command on each main theorem with the module imported.
probe() {
  {
    echo "import $1"
    cat "$here/Surface.lean"
    printf "$2 %s\n" "${theorems[@]}"
  } >"$work/Probe.lean"
  local out
  out=$(lake env lean "$work/Probe.lean" 2>&1) || die "lean failed on the probe file:
$out"
  grep -E $'^[TDMA]\t' <<<"$out" || true
}
probe "$surface_module" "#human_review_surface" >"$work/surface"
probe "$axiom_module" "#human_review_axioms" >"$work/axioms"

# The file of each module, from the files git tracks.
git -C "$top" ls-files --full-name '*.lean' >"$work/files"
awk -F'\t' '$1 == "T" { print $3 } $1 == "D" { print $5 }' "$work/surface" | sort -u | while read -r mod; do
  rel=${mod//./\/}.lean
  file=$(awk -v r="$rel" '$0 == r || substr($0, length($0) - length(r)) == "/" r' "$work/files" | head -n1)
  printf '%s\t%s\n' "$mod" "${file:-?}"
done >"$work/modules"

# The lines that the diff adds or changes, as: file, first line, count (0 for a deletion after
# the line).
git -C "$top" -c core.quotePath=false diff -U0 --no-color --no-renames "$base" HEAD |
  awk '/^\+\+\+ / { file = substr($0, 7); next }
       /^@@ / { split($3, n, ","); sub(/^\+/, "", n[1]); print file "\t" n[1] "\t" (2 in n ? n[2] : 1) }' \
  >"$work/hunks"

# Print the main theorems, then the changed declarations grouped by the main theorems whose
# surface they are on, so that one change that many theorems share shows once.
awk -F'\t' -v OFS='\t' -v table="$table" -v axioms="$work/axioms" '
  FILENAME == ARGV[1] { file[$1] = $2; next }
  FILENAME == ARGV[2] { hf[++nh] = $1; hs[nh] = $2 + 0; hc[nh] = $3 + 0; next }
  function changed(f, a, b,   i) {
    if (a == 0) return "unknown"
    for (i = 1; i <= nh; i++) {
      if (hf[i] != f) continue
      if (hc[i] > 0 && hs[i] <= b && hs[i] + hc[i] - 1 >= a) return "yes"
      if (hc[i] == 0 && hs[i] >= a && hs[i] < b) return "yes"
    }
    return "no"
  }
  $1 == "M" { order[++nt] = $2; missing[$2] = 1; next }
  $1 == "T" {
    order[++nt] = $2; f = file[$3]; c = changed(f, $4, $5)
    stmt[$2] = f ":" $4 "-" $5; stmtc[$2] = c
    print $2, "theorem", $2, f, $4, $5, c > table; next
  }
  $1 == "D" {
    f = file[$5]; c = changed(f, $6, $7)
    print $2, $3, $4, f, $6, $7, c > table
    count[$2]++
    if (c == "no") next
    nchg[$2]++
    if (!($4 in decl)) {
      decls[++nd] = $4
      decl[$4] = $3 " " $4 "  " f ":" $6 "-" $7 (c == "unknown" ? "  (no source lines: check by hand)" : "")
    }
    on[$2, $4] = 1
  }
  END {
    while ((getline line < axioms) > 0) {
      split(line, p, "\t")
      if (p[1] == "A") ax[p[2]] = ax[p[2]] (ax[p[2]] == "" ? "" : ", ") p[3]
    }
    print "Main theorems (" nt "):"
    for (i = 1; i <= nt; i++) {
      t = order[i]
      if (t in missing) { print "  " t ": MISSING, the module does not declare it"; continue }
      s = ""
      if (stmtc[t] != "no") s = s "; its lines changed at " stmt[t] ", check the statement"
      if (nchg[t] > 0) s = s "; " nchg[t] " of the " count[t] + 0 " declarations on its surface changed"
      if (ax[t] != "") s = s "; axioms beyond the standard three: " ax[t]
      if (s == "") unchanged = unchanged (unchanged == "" ? "" : ", ") t
      else print "  " t ": " substr(s, 3)
    }
    if (unchanged != "") print "  Unchanged: " unchanged
    if (nd == 0) exit
    print ""
    print "Changed declarations, grouped by the main theorems whose surface they are on:"
    for (j = 1; j <= nd; j++) {
      d = decls[j]; key = ""
      for (i = 1; i <= nt; i++) if ((order[i], d) in on) key = key (key == "" ? "" : ", ") order[i]
      if (!(key in group)) keys[++nk] = key
      group[key] = group[key] "    " decl[d] "\n"
    }
    for (k = 1; k <= nk; k++) printf "  On %s:\n%s", keys[k], group[keys[k]]
  }' "$work/modules" "$work/hunks" "$work/surface"
