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
# challenge_module and the axioms from its solution_module, and only the axioms in its
# permitted_axioms are not shown. The script also prints the changes to comparator.json. Without comparator.json, give the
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

permitted=propext,Classical.choice,Quot.sound comparator=
if [[ $# -eq 0 ]]; then
  [[ -f comparator.json ]] || die "no comparator.json here: give the module and the theorems"
  surface_module=$(jq -er .challenge_module comparator.json)
  axiom_module=$(jq -er .solution_module comparator.json)
  mapfile -t theorems < <(jq -er '.theorem_names[]' comparator.json)
  permitted=$(jq -r '(.permitted_axioms // []) | join(",")' comparator.json)
  comparator=1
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
# The worktree was clean before the build. A change now came from the build or from someone
# else, and the script cannot tell which: it removes nothing, and says so at the end.
made=$(status)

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
  grep -E $'^[TDMAFR]\t' <<<"$out" | top="$top/" awk -F'\t' -v OFS='\t' '
    { for (i = 2; i <= NF; i++) if (index($i, ENVIRON["top"]) == 1) $i = substr($i, length(ENVIRON["top"]) + 1); print }' || true
}
probe "$surface_module" "${theorems[@]/#/#human_review_surface }" "#human_review_files" >"$work/surface"
probe "$axiom_module" "${theorems[@]/#/#human_review_axioms }" >"$work/axioms"

# The hunks of the diff, as: file, first line, count (0 for a deletion after the line), then the
# first line and count of the removed lines at <base-commit>. Git ends a "+++" line with a tab
# when the file name has a space. The options fix the form of the output, whatever the user's git
# configuration says.
git -C "$top" -c core.quotePath=false diff -U0 --no-color --no-ext-diff --no-renames \
  --src-prefix=a/ --dst-prefix=b/ "$base" HEAD |
  awk -v OFS='\t' '
    # A path that git quotes, such as "b/a\"b.lean", without its quotes and escapes.
    function unquote(p,   out, i, c, n) {
      if (substr(p, 1, 1) != "\"") return p
      p = substr(p, 2, length(p) - 2); out = ""
      for (i = 1; i <= length(p); i++) {
        c = substr(p, i, 1)
        if (c != "\\") { out = out c; continue }
        c = substr(p, ++i, 1)
        if (c ~ /[0-7]/) { n = c + 0; while (substr(p, i + 1, 1) ~ /[0-7]/ && length(n "") < 3) n = n * 8 + substr(p, ++i, 1); out = out sprintf("%c", n) }
        else out = out (c == "t" ? "\t" : c == "n" ? "\n" : c)
      }
      return out
    }
    # The "+++" line is a header only between a "diff --git" line and the first hunk: in a hunk,
    # "+++" can be an added line that starts with "++".
    /^diff --git / { header = 1; file = ""; next }
    header && /^\+\+\+ / { file = substr($0, 5); sub(/\t$/, "", file); file = file == "/dev/null" ? "" : unquote(file); sub(/^b\//, "", file); next }
    /^@@ / {
      header = 0
      if (file == "") next
      split($2, o, ","); sub(/^-/, "", o[1]); split($3, n, ","); sub(/^\+/, "", n[1])
      print file, n[1], (2 in n ? n[2] : 1), o[1], (2 in o ? o[2] : 1)
    }' >"$work/hunks"

# The changed Lean files as they were at <base-commit>, if they were there. They are read here,
# so that no path goes through a shell.
mkdir "$work/base"
: >"$work/basemap"
i=0
while IFS= read -r f; do
  git -C "$top" cat-file -e "$base:$f" 2>/dev/null || continue
  i=$((i + 1))
  git -C "$top" show "$base:$f" >"$work/base/$i" || die "cannot read $f at $base"
  printf '%s\t%s\n' "$f" "$work/base/$i" >>"$work/basemap"
done < <(awk -F'\t' '$1 ~ /\.lean$/ { print $1 }' "$work/hunks" | sort -u)

# Print the main theorems, the changed declarations grouped by the main theorems whose surface
# they are on (so that a change many theorems share shows once), then the changed lines outside
# declarations. Paths come through the environment, so that awk keeps their backslashes.
table=$table top=$top basemap=$work/basemap \
awk -F'\t' -v OFS='\t' -v permitted="$permitted" -v comparator="$comparator" '
  BEGIN {
    table = ENVIRON["table"]
    while ((getline line < ENVIRON["basemap"]) > 0) { split(line, p, "\t"); bpath[p[1]] = p[2] }
  }
  FILENAME == ARGV[1] {
    if ($1 == "A" && !index("," permitted ",", "," $3 ",")) ax[$2] = ax[$2] (ax[$2] == "" ? "" : ", ") $3
    if ($1 == "M") nosolution[$2] = 1
    next
  }
  FILENAME == ARGV[2] { hf[++nh] = $1; hs[nh] = $2 + 0; hc[nh] = $3 + 0; hos[nh] = $4 + 0; hoc[nh] = $5 + 0; next }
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
  # The code of a line: the line without comments, docstrings and the insides of strings. The
  # globals `depth` and `instr` carry the nesting of block comments and an open string from line
  # to line.
  function code(line,   out, i, n, c, d) {
    out = ""; n = length(line); i = 1
    while (i <= n) {
      c = substr(line, i, 1); d = substr(line, i, 2)
      if (instr) { i += c == "\\" ? 2 : 1; if (c == "\"") { instr = 0; out = out "\"" } continue }
      if (d == "/-") { depth++; i += 2; continue }
      if (depth > 0) { if (d == "-/") { depth--; i += 2 } else i++; continue }
      if (d == "--") break
      if (c == "\"") { instr = 1; out = out "\""; i++; continue }
      out = out c; i++
    }
    return out
  }
  # Does a line start a command that changes the declarations after it?
  function command(t) {
    return t ~ /^[[:space:]]*(omit|include|variable|open|section|end|namespace|set_option|attribute|notation|infix|infixl|infixr|prefix|postfix|macro|macro_rules|syntax|elab|elab_rules|local|scoped|universe|export|import|mutual|deriving|seal|unseal|noncomputable[[:space:]]+section)([[:space:]]|$)/
  }
  # Read a file once, from HEAD (v = "") or from <base-commit> (v = "base"), and mark its quiet
  # lines: the ones with no code.
  function load(f, v,   src, r, line, l) {
    if ((v, f) in loaded) return
    loaded[v, f] = 1; l = 0; depth = 0; instr = 0
    src = v == "" ? ENVIRON["top"] "/" f : bpath[f]
    if (src == "") { print "lean-surface.sh: no copy of " f " at the base commit" > "/dev/stderr"; exit 2 }
    while ((r = (getline line < src)) > 0) {
      l++; text[v, f, l] = line
      quiet[v, f, l] = code(line) !~ /[^[:space:]]/
    }
    if (r < 0) { print "lean-surface.sh: cannot read " src > "/dev/stderr"; exit 2 }
    close(src); nlines[v, f] = l
  }
  # The first removed line of hunk i that is code, or "". With cmd, the first that is a command.
  function gone(i, cmd,   l) {
    if (hoc[i] == 0) return ""
    load(hf[i], "base")
    for (l = hos[i]; l < hos[i] + hoc[i]; l++)
      if (!quiet["base", hf[i], l] && (!cmd || command(text["base", hf[i], l]))) return clip(text["base", hf[i], l])
    return ""
  }
  function block(f, a, b, t) { ob_f[++no] = f; ob_a[no] = a; ob_b[no] = b; ob_t[no] = t }
  $1 == "F" { own[$2] = 1; next }
  $1 == "R" { n = ++nr[$2]; ra[$2, n] = $3 + 0; rb[$2, n] = $4 + 0; starts[$2, $3 + 0] = 1; next }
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
    if (c == "yes") nchg[$2]++; else nunk[$2]++
    key = $4 "\t" f
    if (!(key in decl)) {
      decls[++nd] = key
      decl[key] = $3 " " $4 "  " f ":" $6 "-" $7 (c == "unknown" ? "  (no source lines: check by hand)" : "")
    }
    on[$2, key] = 1
  }
  END {
    # Find the changed code lines that no declaration covers. Blank lines, comments and
    # docstrings are left out. Each block of them is ob_f[k]:ob_a[k]-ob_b[k]. A block of removed
    # code has ob_b[k] = 0 when the hunk only removes lines, and -1 when it also adds some.
    for (i = 1; i <= nh; i++) {
      f = hf[i]
      if (!(f in own)) continue
      # A removed command counts wherever it was, since the script does not know where the
      # declarations were at <base-commit>.
      gc = gone(i, 1)
      if (gc != "") block(f, hs[i], hc[i] == 0 ? 0 : -1, gc)
      g = gc == "" ? gone(i, 0) : ""
      if (hc[i] == 0) {
        if (g != "" && !covered(f, hs[i], 1)) block(f, hs[i], 0, g)
        continue
      }
      load(f, "")
      first = 0
      for (l = hs[i]; l <= hs[i] + hc[i]; l++) {
        if (l < hs[i] + hc[i] && !quiet["", f, l] && !covered(f, l, 0)) { if (!first) first = l; last = l; continue }
        if (first) { ob_f[++no] = f; ob_a[no] = first; ob_b[no] = last; ob_t[no] = clip(text["", f, first]); first = 0 }
      }
      # Removed code may have been outside every declaration, unless declarations cover every
      # added line and none of those lines starts a declaration.
      if (g != "")
        for (l = hs[i]; l < hs[i] + hc[i]; l++)
          if (!covered(f, l, 0) || (f, l) in starts) { ob_f[++no] = f; ob_a[no] = hs[i]; ob_b[no] = -1; ob_t[no] = g; break }
    }
    # A line that the diff leaves as it was can still turn into a comment, or out of one, when
    # added or removed lines open or close a block comment. Walk each changed file of the
    # workspace, with delta the number of lines that the hunks above add.
    for (i = 1; i <= nh; i++) { f = hf[i]; if (f in own && (f in bpath)) fh[f, ++fn[f]] = i }
    for (f in fn) {
      load(f, ""); load(f, "base")
      k = 1; delta = 0
      for (l = 1; l <= nlines["", f]; l++) {
        while (k <= fn[f]) {
          j = fh[f, k]
          if (hc[j] > 0 && hs[j] + hc[j] - 1 < l) { delta += hc[j] - hoc[j]; k++ }
          else if (hc[j] == 0 && hs[j] < l) { delta -= hoc[j]; k++ }
          else break
        }
        if (k <= fn[f] && hc[j] > 0 && hs[j] <= l) continue
        if (quiet["", f, l] == quiet["base", f, l - delta]) continue
        t = quiet["", f, l] ? "now in a comment" : "now out of a comment"
        if (quiet["", f, l] || command(text["", f, l]) || !covered(f, l, 0)) block(f, l, -2, t ": " clip(text["", f, l]))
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
      if (nunk[t] > 0) s = s "; " nunk[t] " declarations on its surface have no source lines, check them by hand"
      if (t in below) s = s "; changed code outside declarations sits above it or its surface, see the end"
      if (ax[t] != "") s = s "; axioms beyond the " (comparator ? "permitted ones" : "standard three") ": " ax[t]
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
        print "  " ob_f[k] ":" (ob_b[k] == 0 ? " removed after line " ob_a[k] : ob_b[k] == -1 ? ob_a[k] ": removed" : ob_b[k] == -2 ? ob_a[k] : ob_a[k] (ob_b[k] > ob_a[k] ? "-" ob_b[k] : "")) ": " ob_t[k] \
          (under[k] == "" ? "" : "\n      above the statement or surface of: " under[k])
    }
  }' "$work/axioms" "$work/hunks" "$work/surface"

if [[ -n $made ]]; then
  echo
  echo "The build changed the worktree. The script cannot tell the build's files from other changes, so remove nothing by guesswork: ask the user how to handle them. codex-check.sh needs a clean worktree. Usually the project should ignore .lake/ or commit lake-manifest.json:"
  echo "$made"
fi
