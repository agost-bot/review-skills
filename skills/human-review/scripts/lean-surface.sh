#!/usr/bin/env bash
# Usage, from the root of a Lake project (the directory with the lakefile):
#   lean-surface.sh <base-commit> <table.tsv>                      # the project has comparator.json
#   lean-surface.sh <base-commit> <table.tsv> <module> <theorem>...
#
# Shows which main theorems may mean something different at HEAD than at <base-commit>. A
# theorem means what its statement says, and the statement means what every declaration it
# mentions means, to the end: the trusted surface. The script prints, for each main theorem, the
# declarations of its trusted surface that the diff from <base-commit> to HEAD touches, and the
# axioms it depends on at HEAD beyond propext, Classical.choice and Quot.sound. It also prints
# the changed lines that no declaration covers, in the files that the main theorems' module
# imports: commands such as `variable`, `open` and `notation` there can change a statement too.
#
# With comparator.json, the main theorems are its theorem_names: the surface comes from its
# challenge_module and the axioms from its solution_module, and axioms that it permits are not
# shown. The script also prints the changes to comparator.json. Without comparator.json, give the
# module that declares the main theorems and their full names.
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
top=$(realpath "$(git rev-parse --show-toplevel)")
prefix=$(git rev-parse --show-prefix)
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "unknown commit: $base"
status() { git -C "$top" status --porcelain --untracked-files=normal --ignore-submodules=none; }
changes=$(status) || die "git status failed"
[[ -z $changes ]] || die "commit or remove these changes first, so that the build is HEAD:
$changes"

permitted=
if [[ $# -eq 0 ]]; then
  [[ -f comparator.json ]] || die "no comparator.json here: give the module and the theorems"
  surface_module=$(jq -er .challenge_module comparator.json)
  axiom_module=$(jq -er .solution_module comparator.json)
  mapfile -t theorems < <(jq -er '.theorem_names[]' comparator.json)
  permitted=$(jq -r '(.permitted_axioms // []) | join(",")' comparator.json)
  old=$(git show "$base:${prefix}comparator.json" 2>/dev/null || echo '{}')
  echo "Changes to comparator.json since $base:"
  jq -nr --argjson old "$old" --slurpfile new comparator.json '
    def d(f; what):
      ((($new[0] | f // []) - ($old | f // []))[] | "  added \(what): \(.)"),
      ((($old | f // []) - ($new[0] | f // []))[] | "  removed \(what): \(.)");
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
made=$(status)
if [[ -n $made ]]; then
  echo "The build made these files. Remove them when you are done, unless they belong in the pull request:"
  echo "$made"
  echo
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# probe <module> <command>...: run the commands with the module imported. Paths become relative
# to the top of the repository.
probe() {
  local module=$1 out
  shift
  {
    echo "import $module"
    cat "$here/Surface.lean"
    printf '%s\n' "$@"
  } >"$work/Probe.lean"
  out=$(lake env lean "$work/Probe.lean" 2>&1) || die "lean failed on the probe file:
$out"
  grep -E $'^[TDMAFR]\t' <<<"$out" | awk -F'\t' -v OFS='\t' -v top="$top/" '
    { for (i = 2; i <= NF; i++) if (index($i, top) == 1) $i = substr($i, length(top) + 1); print }' || true
}
probe "$surface_module" "${theorems[@]/#/#human_review_surface }" "#human_review_files" >"$work/surface"
probe "$axiom_module" "${theorems[@]/#/#human_review_axioms }" >"$work/axioms"

# The lines that the diff adds or changes, as: file, first line, count (0 for a deletion after
# the line). Git ends a "+++" line with a tab when the file name has a space.
# For a deletion, the fourth field is the first removed line that is not blank or a comment.
git -C "$top" -c core.quotePath=false diff -U0 --no-color --no-renames "$base" HEAD |
  awk -v OFS='\t' '
    function flush() { if (h != "") print h, gone; h = "" }
    /^\+\+\+ / { flush(); file = substr($0, 7); sub(/\t$/, "", file); next }
    /^@@ / { flush(); split($3, n, ","); sub(/^\+/, "", n[1]); h = file "\t" n[1] "\t" (2 in n ? n[2] : 1); gone = ""; next }
    /^-/ && h != "" && gone == "" { t = substr($0, 2); if (t !~ /^[[:space:]]*($|--|\/-|-\/)/) gone = t }
    END { flush() }' >"$work/hunks"

# Print the main theorems, the changed declarations grouped by the main theorems whose surface
# they are on (so that a change many theorems share shows once), then the changed lines outside
# declarations.
awk -F'\t' -v OFS='\t' -v table="$table" -v permitted="$permitted" -v top="$top" '
  FILENAME == ARGV[1] {
    if ($1 == "A" && !index("," permitted ",", "," $3 ",")) ax[$2] = ax[$2] (ax[$2] == "" ? "" : ", ") $3
    if ($1 == "M") nosolution[$2] = 1
    next
  }
  FILENAME == ARGV[2] { hf[++nh] = $1; hs[nh] = $2 + 0; hc[nh] = $3 + 0; hg[nh] = $4; next }
  function changed(f, a, b,   i) {
    if (a == 0) return "unknown"
    for (i = 1; i <= nh; i++) {
      if (hf[i] != f) continue
      if (hc[i] > 0 && hs[i] <= b && hs[i] + hc[i] - 1 >= a) return "yes"
      if (hc[i] == 0 && hs[i] >= a && hs[i] < b) return "yes"
    }
    return "no"
  }
  function covered(f, l, strict,   i) {
    for (i = 1; i <= nr[f]; i++)
      if (ra[f, i] <= l && (strict ? l < rb[f, i] : l <= rb[f, i])) return 1
    return 0
  }
  function clip(t) { sub(/^[[:space:]]+/, "", t); return length(t) > 70 ? substr(t, 1, 70) "..." : t }
  # Read a file of HEAD once, and mark its quiet lines: blank, comment, docstring or import.
  function load(f,   line, l, depth, t, opens, closes) {
    if (f in loaded) return
    loaded[f] = 1; l = 0; depth = 0
    while ((getline line < (top "/" f)) > 0) {
      l++; text[f, l] = line; t = line; sub(/^[[:space:]]+/, "", t)
      quiet[f, l] = depth > 0 || t == "" || t ~ /^(--|\/-|import[[:space:]])/
      if (t ~ /^--/) continue
      opens = gsub(/\/-/, "&", t); closes = gsub(/-\//, "&", t)
      depth += opens - closes
      if (depth < 0) depth = 0
    }
    close(top "/" f)
  }
  $1 == "F" { own[$2] = 1; next }
  $1 == "R" { n = ++nr[$2]; ra[$2, n] = $3 + 0; rb[$2, n] = $4 + 0; next }
  $1 == "M" { order[++nt] = $2; missing[$2] = 1; next }
  $1 == "T" {
    order[++nt] = $2; c = changed($3, $4, $5)
    stmt[$2] = $3 ":" $4 "-" $5; stmtc[$2] = c; sf[$2, 0] = $3; sa[$2, 0] = $4 + 0
    print $2, "theorem", $2, $3, $4, $5, c > table; next
  }
  $1 == "D" {
    f = $5; c = changed(f, $6, $7)
    print $2, $3, $4, f, $6, $7, c > table
    count[$2]++; sf[$2, count[$2]] = f; sa[$2, count[$2]] = $6 + 0
    if (c == "no") next
    nchg[$2]++
    if (!($4 in decl)) {
      decls[++nd] = $4
      decl[$4] = $3 " " $4 "  " f ":" $6 "-" $7 (c == "unknown" ? "  (no source lines: check by hand)" : "")
    }
    on[$2, $4] = 1
  }
  END {
    # Find the changed code lines that no declaration covers. Blank lines, comments, docstrings
    # and imports are left out. Each block of them is ob_f[k]:ob_a[k]-ob_b[k].
    for (i = 1; i <= nh; i++) {
      f = hf[i]
      if (!(f in own)) continue
      if (hc[i] == 0) {
        if (hg[i] != "" && !covered(f, hs[i], 1)) { ob_f[++no] = f; ob_a[no] = hs[i]; ob_b[no] = 0; ob_t[no] = clip(hg[i]) }
        continue
      }
      load(f)
      first = 0
      for (l = hs[i]; l <= hs[i] + hc[i]; l++) {
        if (l < hs[i] + hc[i] && !quiet[f, l] && !covered(f, l, 0)) { if (!first) first = l; last = l; continue }
        if (first) { ob_f[++no] = f; ob_a[no] = first; ob_b[no] = last; ob_t[no] = clip(text[f, first]); first = 0 }
      }
    }
    # Such a block can change every declaration below it in its file. Mark the main theorems
    # whose statement or surface has a declaration below one.
    for (k = 1; k <= no; k++)
      for (i = 1; i <= nt; i++) {
        t = order[i]
        for (j = 0; j <= count[t]; j++)
          if (sf[t, j] == ob_f[k] && sa[t, j] > ob_a[k]) { below[t] = 1; under[k] = under[k] (under[k] == "" ? "" : ", ") t; break }
      }
    print "Main theorems (" nt "):"
    for (i = 1; i <= nt; i++) {
      t = order[i]
      if (t in missing) { print "  " t ": MISSING, the module does not declare it"; continue }
      s = ""
      if (t in nosolution) s = s "; MISSING from the solution module"
      if (stmtc[t] != "no") s = s "; its lines changed at " stmt[t] ", check the statement"
      if (nchg[t] > 0) s = s "; " nchg[t] " of the " count[t] + 0 " declarations on its surface changed"
      if (t in below) s = s "; changed code outside declarations sits above it or its surface, see the end"
      if (ax[t] != "") s = s "; axioms beyond the " (permitted == "" ? "standard three" : "permitted ones") ": " ax[t]
      if (s == "") unchanged = unchanged (unchanged == "" ? "" : ", ") t
      else print "  " t ": " substr(s, 3)
    }
    if (unchanged != "") print "  Unchanged: " unchanged
    if (nd > 0) {
      print ""
      print "Changed declarations, grouped by the main theorems whose surface they are on:"
      for (j = 1; j <= nd; j++) {
        d = decls[j]; key = ""
        for (i = 1; i <= nt; i++) if ((order[i], d) in on) key = key (key == "" ? "" : ", ") order[i]
        if (!(key in group)) keys[++nk] = key
        group[key] = group[key] "    " decl[d] "\n"
      }
      for (k = 1; k <= nk; k++) printf "  On %s:\n%s", keys[k], group[keys[k]]
    }
    if (no > 0) {
      print ""
      print "Changed code outside every declaration, in files that the main theorems import. A `variable`, `open`, `notation`, `set_option` or `attribute` here can change the declarations below it without a change to their lines:"
      for (k = 1; k <= no; k++)
        print "  " ob_f[k] ":" (ob_b[k] == 0 ? " removed after line " ob_a[k] : ob_a[k] (ob_b[k] > ob_a[k] ? "-" ob_b[k] : "")) ": " ob_t[k] \
          (under[k] == "" ? "" : "\n      above the statement or surface of: " under[k])
    }
  }' "$work/axioms" "$work/hunks" "$work/surface"
