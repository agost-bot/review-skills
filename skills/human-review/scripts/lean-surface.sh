#!/usr/bin/env bash
# Usage, from the root of a Lake project (the directory with the lakefile):
#   lean-surface.sh <base-commit> <table.tsv>                      # the project has comparator.json
#   lean-surface.sh <base-commit> <table.tsv> <module> <theorem>...
#
# Shows which main theorems mean something different at HEAD than at <base-commit>. A theorem
# means what its statement says, and the statement means what every declaration it mentions
# means, to the end: the trusted surface. The script builds both commits from scratch, each in a
# temporary copy, and compares what Lean made of each statement and of each declaration on each
# surface: Surface.lean says how. So any edit that changes what Lean made counts, wherever it is,
# such as a `variable` line, a comment marker or a definition that shadows another, and an edit
# to a proof, a comment or the layout does not.
#
# With comparator.json, the main theorems are its theorem_names. The script compares their
# surfaces in its challenge_module and in its solution_module, which fills in its
# definition_names, prints the axioms that each theorem depends on in the solution_module beyond
# its permitted_axioms, and prints the changes to comparator.json. Without comparator.json, give
# the module that declares the main theorems and their full names: the script prints the axioms
# beyond propext, Classical.choice and Quot.sound.
#
# <table.tsv> gets each main theorem and every declaration of this workspace on its surface,
# one per line:
#   theorem, kind, name, file, first line, last line, change since <base-commit>
# The change is "no", "changed", "new" (a main theorem that was not there), "joined" (on this
# surface at HEAD only), "left" (on this surface at <base-commit> only, with the file and lines
# of <base-commit>) or "unknown" (when <base-commit> did not build).
#
# Lake and Lean run in a bubblewrap sandbox, where only the script's temporary directory, and
# Mathlib's cache, can be written, so the worktree and its packages stay as they are. Each copy
# clones the git packages that its lake-manifest.json pins from the worktree's checkouts of them,
# sources only, or Lake fetches them, and builds them from scratch with an empty Lake cache,
# except for Mathlib, whose build files `lake exe cache get` fetches. The script stops if Lean
# would read modules or build files from outside the copy and the toolchain, or if a symlink in
# the commit leads out of it.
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
bwrap --ro-bind / / --dev /dev --proc /proc true 2>/dev/null ||
  die "bubblewrap (bwrap) is missing or cannot run here. The builds run in its sandbox, so that they cannot change files outside their copies: install it, or review the Lean changes by hand"
status() { git -C "$top" status --porcelain --untracked-files=normal --ignore-submodules=none; }
changes=$(status) || die "git status failed"
[[ -z $changes ]] || die "commit or remove these changes first, so that the build is HEAD:
$changes"

permitted=propext,Classical.choice,Quot.sound comparator=
if [[ $# -eq 0 ]]; then
  [[ -f comparator.json ]] || die "no comparator.json here: give the module and the theorems"
  challenge=$(jq -er .challenge_module comparator.json)
  solution=$(jq -er .solution_module comparator.json)
  mapfile -t theorems < <(jq -er '.theorem_names[]' comparator.json)
  permitted=$(jq -r '(.permitted_axioms // []) | join(",")' comparator.json)
  comparator=1
  old=$(git show "$base:${prefix}comparator.json" 2>/dev/null || echo '{}')
  base_challenge=$(jq -r --arg m "$challenge" '.challenge_module // $m' <<<"$old")
  base_solution=$(jq -r --arg m "$solution" '.solution_module // $m' <<<"$old")
  echo "Changes to comparator.json since $base:"
  jq -nr --argjson old "$old" --slurpfile new comparator.json '
    $new[0] as $n | [($old | keys[]), ($n | keys[])] | unique | map(. as $k |
      if ($old[$k] | type) == "array" or ($n[$k] | type) == "array" then
        ((($n[$k] // []) - ($old[$k] // []))[] | "  added to \($k): \(.)"),
        ((($old[$k] // []) - ($n[$k] // []))[] | "  removed from \($k): \(.)")
      elif $old[$k] != $n[$k] then "  \($k): \($old[$k] | tojson) became \($n[$k] | tojson)"
      else empty end) | if length == 0 then "  none" else .[] end'
  echo
else
  challenge=$1 solution=$1 base_challenge=$1 base_solution=$1
  shift
  theorems=("$@")
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/tmp"
# Mathlib's cache directory, as Mathlib's Cache/IO.lean picks it.
if [[ -n ${MATHLIB_CACHE_DIR+x} ]]; then mcache=$MATHLIB_CACHE_DIR
elif [[ -n ${XDG_CACHE_HOME+x} ]]; then mcache=$XDG_CACHE_HOME/mathlib
else mcache=$HOME/.cache/mathlib; fi
writable=()

# Lake builds both commits from scratch, each in a copy, so that the worktree stays as it is. It
# does not track every file that a module reads, such as one that `include_str` reads, so earlier
# build files could hide a change.

# copy <commit> <name>: check the commit out into $work/<name> through a temporary index, so that
# the repository's index stays as it is. Prints the copy's top directory.
copy() {
  local root=$work/$2
  mkdir "$root" && root=$(realpath "$root") &&
    GIT_INDEX_FILE=$work/$2.index git -C "$top" read-tree "$1" &&
    GIT_INDEX_FILE=$work/$2.index git -C "$top" checkout-index -a --prefix="$root/" &&
    echo "$root"
}

# run <side> <project dir> <command>...: run the command in the project directory of a copy, in a
# sandbox where only $work, and what $writable adds, can be written. Each side has a Lake cache of
# its own, empty at first, so that neither build restores build files from the other or from
# earlier builds.
run() {
  local side=$1 dir=$2
  shift 2
  bwrap --die-with-parent --ro-bind / / --dev /dev --proc /proc --bind "$work" "$work" "${writable[@]}" \
    --unsetenv LEAN_PATH --unsetenv LEAN_SRC_PATH --setenv TMPDIR "$work/tmp" \
    --setenv LAKE_CACHE_DIR "$work/$side.lake-cache" --chdir "$dir" "$@"
}

# links <copy top> <commit>: print the first symlink in the commit that leads out of the copy,
# through which the build would read or write files outside it, and fail.
links() {
  local l t
  while IFS= read -r -d '' l; do
    t=$(realpath -m -- "$l")
    [[ $t == "$1" || $t == "$1"/* ]] ||
      { echo "$2 has a symlink, ${l#"$1"/}, that leads out of the project, to $t"; return 1; }
  done < <(find "$1" -type l -print0)
}

# packages <side> <project dir> <copy top> <commit>: clone each git package that the copy's
# lake-manifest.json pins from the worktree's checkout of it, if that has the pinned revision:
# the sources alone, in a repository of its own, so that the build reuses no earlier build files.
# Lake fetches the others, and path packages come from the copy itself.
packages() {
  local side=$1 dir=$2 ctop=$3 pkgs dest name type rev url src fetched=()
  [[ -f $dir/lake-manifest.json ]] || return 0
  pkgs=$(jq -r '.packagesDir // ".lake/packages"' "$dir/lake-manifest.json")
  dest=$(cd "$dir" && realpath -m -- "$pkgs")
  [[ $dest == "$ctop"/* ]] || return 0 # paths stops the script
  while IFS=$'\t' read -r name type rev url; do
    [[ $type == git && ! -e $dest/$name && ! -L $dest/$name ]] || continue
    src=$(realpath -m -- "$pkgs/$name")
    if git -C "$src" cat-file -e "$rev^{commit}" 2>/dev/null &&
      run "$side" "$dir" sh -c 'git clone -q --no-checkout "$1" "$2" && git -C "$2" checkout -q --detach "$3" &&
        git -C "$2" remote set-url origin "$4"' sh "$src" "$dest/$name" "$rev" "$url" 2>/dev/null; then
      continue
    fi
    run "$side" "$dir" rm -rf -- "$dest/$name"
    fetched+=("$name")
  done < <(jq -r '(.packages // [])[] | [.name, .type, .rev // "", .url // ""] | @tsv' "$dir/lake-manifest.json")
  [[ ${#fetched[@]} -eq 0 ]] ||
    echo "lean-surface.sh: Lake fetches ${fetched[*]} into the copy of $4, which can take long" >&2
}

# paths <side> <project dir> <copy top> <commit>: print the first directory outside the copy and
# the toolchain that Lean would read modules or build files from, and fail. A package or build
# directory outside the copy, such as an absolute buildDir or a path package outside the project,
# would make the comparison read files that the commit does not hold.
paths() {
  local side=$1 dir=$2 ctop=$3 tc out e r
  out=$(run "$side" "$dir" lake env sh -c 'printf "%s\n" "$(lean --print-prefix)" "$LEAN_PATH:$LEAN_SRC_PATH"' 2>"$work/env.log") ||
    { echo "Lake could not set up the copy of $4:"; cat "$work/env.log"; return 1; }
  tc=$(realpath -m -- "$(head -n1 <<<"$out")")
  IFS=: read -ra es <<<"$(tail -n1 <<<"$out")"
  for e in "${es[@]}"; do
    [[ -n $e ]] || continue
    r=$(cd "$dir" && realpath -m -- "$e")
    [[ $r == "$ctop" || $r == "$ctop"/* || $r == "$tc"/* ]] ||
      { echo "at $4, Lean would read modules or build files from $r, outside the project"; return 1; }
  done
}

# prepare <side> <copy top> <project dir> <commit>: get the copy ready to build. Prints why it
# cannot, and fails.
prepare() {
  local side=$1 ctop=$2 dir=$3
  links "$ctop" "$4" || return 1
  # elan installs the toolchain, outside the sandbox.
  (cd "$dir" && lake --version) >/dev/null 2>&1 || true
  packages "$side" "$dir" "$ctop" "$4"
  paths "$side" "$dir" "$ctop" "$4" || return 1
  if jq -e '(.packages // [])[] | select(.name == "mathlib")' "$dir/lake-manifest.json" >/dev/null 2>&1; then
    mkdir -p "$mcache"
    writable=(--bind "$(realpath "$mcache")" "$(realpath "$mcache")")
    run "$side" "$dir" lake exe cache get >"$work/cache.log" 2>&1 ||
      echo "lean-surface.sh: lake exe cache get failed in the copy of $4, so Lake builds Mathlib, which takes long" >&2
    writable=()
  fi
}

# probe <side> <project dir> <top> <module> <output> <command>...: run the commands with the
# module imported. Paths become relative to <top>.
probe() {
  local side=$1 dir=$2 root=$3 module=$4 dest=$5 out
  shift 5
  {
    echo "import $module"
    cat "$here/Surface.lean"
    printf '%s\n' "$@"
  } >"$work/Probe.lean"
  out=$(run "$side" "$dir" lake env lean "$work/Probe.lean" 2>&1) || { printf '%s\n' "$out"; return 1; }
  grep -E $'^[TSXDMA]\t' <<<"$out" | root="$root/" awk -F'\t' -v OFS='\t' '
    { for (i = 2; i <= NF; i++) if (index($i, ENVIRON["root"]) == 1) $i = substr($i, length(ENVIRON["root"]) + 1); print }' >"$dest" || true
}
# Both modules count when they differ at either commit.
roles=c
[[ $solution == "$challenge" && $base_solution == "$base_challenge" ]] || roles="c s"
surface="#human_review_surface ${theorems[*]}"

htop=$(copy HEAD head) || die "cannot copy HEAD"
hdir=$htop/$prefix
err=$(prepare head "$htop" "$hdir" HEAD) || die "$err
Review the Lean changes by hand."
log=$(run head "$hdir" lake build "+$challenge:olean" "+$solution:olean" 2>&1) || die "lake build failed:
$log"
err=$(probe head "$hdir" "$htop" "$challenge" "$work/h.c" "$surface") || die "lean failed on the probe of $challenge:
$err"
if [[ $roles != c ]]; then
  err=$(probe head "$hdir" "$htop" "$solution" "$work/h.s" "$surface") || die "lean failed on the probe of $solution:
$err"
fi
err=$(probe head "$hdir" "$htop" "$solution" "$work/axioms" "${theorems[@]/#/#human_review_axioms }") ||
  die "lean failed on the axioms of $solution:
$err"

btop=$(copy "$base" base) || die "cannot copy $base"
bdir=$btop/$prefix
nobase=
if [[ -f $bdir/lakefile.toml || -f $bdir/lakefile.lean ]]; then
  cmp -s lean-toolchain "$bdir/lean-toolchain" ||
    echo "lean-surface.sh: lean-toolchain differs at $base, so elan may fetch it" >&2
  if ! prepare base "$btop" "$bdir" "$base" >"$work/base.log" ||
    ! run base "$bdir" lake build "+$base_challenge:olean" "+$base_solution:olean" >"$work/base.log" 2>&1; then
    nobase=1
  elif ! probe base "$bdir" "$btop" "$base_challenge" "$work/b.c" "$surface" >"$work/base.log" ||
    { [[ $roles != c ]] && ! probe base "$bdir" "$btop" "$base_solution" "$work/b.s" "$surface" >"$work/base.log"; }; then
    nobase=1
  fi
else
  nobase=1
  echo "no lakefile in ${prefix:-the top directory} at $base" >"$work/base.log"
fi
[[ -z $nobase ]] || : >"$work/b.c" >"$work/b.s"
[[ $roles != c ]] || : >"$work/h.s" >"$work/b.s"

# Compare, then print the main theorems, the statements that changed, and the declarations that
# changed, grouped by the main theorems whose surface they are on (so that a change that many
# theorems share shows once). Paths come through the environment, so that awk keeps their
# backslashes.
table=$table base=$base nobase=$nobase roles=$roles \
awk -F'\t' -v OFS='\t' -v permitted="$permitted" -v comparator="$comparator" '
  FILENAME == ARGV[1] {
    if ($1 == "A" && !index("," permitted ",", "," $3 ",")) ax[$2] = ax[$2] (ax[$2] == "" ? "" : ", ") $3
    if ($1 == "M") nosolution[$2] = 1
    next
  }
  # The other files are b.c, h.c, b.s and h.s: side b or h (<base-commit> or HEAD), role c or s
  # (the challenge or the solution module).
  FNR == 1 { n = split(FILENAME, p, "/"); side = substr(p[n], 1, 1); role = substr(p[n], 3, 1) }
  $1 == "T" {
    if (side == "h" && role == "c") order[++nt] = $2
    present[side, role, $2] = 1; tfp[side, role, $2] = $6; loc[side, role, $2] = $3 ":" $4 "-" $5
    tinfo[side, role, $2] = $7 "\t" $2 "\t" $3 "\t" $4 "\t" $5
    if (side == "h" && $7 != "theorem") notthm[$2] = notthm[$2] "; a " $7 ", not a theorem" (role == "s" ? ", in the solution module" : "")
    next
  }
  $1 == "M" { if (side == "h" && role == "c") { order[++nt] = $2; missing[$2] = 1 }; next }
  $1 == "S" { text[side, role, $2] = text[side, role, $2] "      " $3 "\n"; next }
  $1 == "X" { full[side, role, $2] = full[side, role, $2] " " $3; next }
  $1 == "D" {
    t = $2; k = $3
    kl[side, role, t, ++kn[side, role, t]] = k
    fp[side, role, t, k] = $9
    anyfp[side, role, k] = $9
    info[side, role, k] = $4 "\t" $5 "\t" $6 "\t" $7 "\t" $8
    own[side, role, k] = $10
    next
  }
  # One change of declaration k in role r, with status s, on the surface of theorem t.
  function note(t, r, k, s, sd,   e, f) {
    split(info[sd, r, k], f, "\t")
    if (own[sd, r, k] == 1) {
      e = f[3] SUBSEP k SUBSEP s
      if (!((t, e) in on)) { on[t, e] = 1; if (s == "changed") nchg[t]++; else if (s == "joined") njoin[t]++; else nleft[t]++ }
      if (!(e in desc)) {
        ents[++ne] = e
        desc[e] = s " " f[1] " " f[2] "  " f[3] ":" f[4] "-" f[5] (s == "left" ? " (at " ENVIRON["base"] ")" : "")
      }
    } else if (s == "changed") {
      e = f[3] SUBSEP k
      if (!((t, e) in depon)) { depon[t, e] = 1; ndep[t]++ }
      if (!(e in ddesc)) { dents[++nde] = e; ddesc[e] = f[1] " " f[2] "  (" f[3] ")" }
    }
  }
  # The words where a and b differ: from the first that differs to the last, at most 40 each.
  function middle(a, b,   na, nb, ta, tb, p, q, i, sa, sb) {
    na = split(a, ta, /[[:space:]]+/); nb = split(b, tb, /[[:space:]]+/)
    for (p = 0; p < na && p < nb && ta[p + 1] == tb[p + 1]; p++);
    for (q = 0; q < na - p && q < nb - p && ta[na - q] == tb[nb - q]; q++);
    for (i = p + 1; i <= na - q && i <= p + 40; i++) sa = sa " " ta[i]
    for (i = p + 1; i <= nb - q && i <= p + 40; i++) sb = sb " " tb[i]
    return "        at " ENVIRON["base"] ":" sa "\n        at HEAD:" sb "\n"
  }
  function row(t, sd, r, k, s,   f, key) {
    if (k == "") split(tinfo[sd, r, t], f, "\t")
    else if (own[sd, r, k] != 1) return
    else split(info[sd, r, k], f, "\t")
    key = t SUBSEP k SUBSEP f[3]
    if (key in rowdone) return
    rowdone[key] = 1
    print t, f[1], f[2], f[3], f[4], f[5], s > ENVIRON["table"]
  }
  END {
    printf "" > ENVIRON["table"]
    nobase = ENVIRON["nobase"] != ""
    nr = split(ENVIRON["roles"], roles, " ")
    for (i = 1; i <= nt; i++) {
      t = order[i]
      for (j = 1; j <= nr; j++) {
        r = roles[j]
        if (!present["h", r, t]) continue
        # A theorem that the solution module has only since <base-commit>, while the challenge
        # module had it: what it depends on in the solution module counts where it differs from
        # the challenge module, as the implementation of a definition_names entry does.
        snew = r == "s" && !nobase && !present["b", "s", t] && present["b", "c", t]
        if (snew) {
          news[t] = 1
          if (tfp["h", "s", t] != tfp["h", "c", t]) stmtc[t, "s"] = 1
        }
        row(t, "h", r, "", nobase ? "unknown" : !present["b", r, t] ? "new" : tfp["b", r, t] != tfp["h", r, t] ? "changed" : "no")
        for (n = 1; n <= kn["h", r, t]; n++) {
          k = kl["h", r, t, n]
          if (own["h", r, k] == 1 && !((t, k) in ownseen)) { ownseen[t, k] = 1; count[t]++ }
          if (nobase) { row(t, "h", r, k, "unknown"); continue }
          if ((("b", r, t, k) in fp)) s = fp["b", r, t, k] == fp["h", r, t, k] ? "no" : "changed"
          else s = (("b", r, k) in anyfp) && anyfp["b", r, k] != fp["h", r, t, k] ? "changed" : "joined"
          row(t, "h", r, k, s)
          # On a new theorem every declaration joined, which says nothing.
          if (s == "changed" || (s == "joined" && present["b", r, t])) note(t, r, k, s, "h")
          else if (s == "joined" && snew && (!(("h", "c", t, k) in fp) || fp["h", "c", t, k] != fp["h", "s", t, k]))
            note(t, r, k, s, "h")
        }
        if (!present["b", r, t]) continue
        if (tfp["b", r, t] != tfp["h", r, t]) stmtc[t, r] = 1
        for (n = 1; n <= kn["b", r, t]; n++) {
          k = kl["b", r, t, n]
          if (!(("h", r, t, k) in fp)) { row(t, "b", r, k, "left"); note(t, r, k, "left", "b") }
        }
      }
    }
    print "Main theorems (" nt "):"
    for (i = 1; i <= nt; i++) {
      t = order[i]; s = ""
      if (t in missing) s = s "; MISSING"
      if (comparator && (t in nosolution)) s = s "; MISSING from the solution module"
      s = s notthm[t]
      if (!(t in missing)) {
        if (nobase) s = s "; not compared, because " ENVIRON["base"] " did not build (see the end)"
        else if (!present["b", "c", t]) s = s "; new: not at " ENVIRON["base"]
        else if (t in news) s = s "; new in the solution module: not there at " ENVIRON["base"]
        if ((t, "c") in stmtc) s = s "; statement changed" (((t, "s") in stmtc) ? ", in both modules" : "")
        else if ((t, "s") in stmtc) s = s "; statement changed in the solution module"
        if (nchg[t] + njoin[t] + nleft[t] > 0)
          s = s "; of the " count[t] + 0 " declarations of this workspace on its surface, " \
            substr((nchg[t] ? ", " nchg[t] " changed" : "") (njoin[t] ? ", " njoin[t] " joined" : "") \
              (nleft[t] ? ", " nleft[t] " left" : ""), 3)
        if (ndep[t] > 0) s = s "; " ndep[t] " declarations of the toolchain or packages on its surface changed"
      }
      if (ax[t] != "") s = s "; axioms beyond the " (comparator ? "permitted ones" : "standard three") ": " ax[t]
      if (s == "") unchanged = unchanged (unchanged == "" ? "" : ", ") t
      else print "  " t ": " substr(s, 3)
    }
    if (unchanged != "") print "  Unchanged: " unchanged
    for (i = 1; i <= nt; i++) {
      t = order[i]
      if ((t in missing) || nobase || (present["b", "c", t] && !((t, "c") in stmtc) && !((t, "s") in stmtc))) continue
      if (!head_printed++) { print ""; print "Statements that changed, as Lean prints them, with every `variable` filled in:" }
      for (j = 1; j <= nr; j++) {
        r = roles[j]
        if (!present["h", r, t] || (present["b", r, t] && tfp["b", r, t] == tfp["h", r, t])) continue
        # The solution module states the theorem as the challenge module does, as it should.
        if (r == "s" && text["h", "s", t] == text["h", "c", t] && text["b", "s", t] == text["b", "c", t]) continue
        where = r == "s" ? " in the solution module" : ""
        if (present["b", r, t] && text["b", r, t] == text["h", r, t]) {
          printf "  %s%s, at %s:\n%s", t, where, loc["h", r, t], text["h", r, t]
          if (full["b", r, t] == full["h", r, t])
            print "    It prints the same at both commits, even with pp.all: the order of its universe parameters changed, or a declaration without a line of its own that the statement uses, such as one whose name starts with `_`."
          else {
            print "    It prints the same at both commits: an implicit argument or an instance changed. With pp.all, the words that differ:"
            printf "%s", middle(full["b", r, t], full["h", r, t])
          }
          continue
        }
        if (present["b", r, t]) printf "  %s%s at %s:\n%s", t, where, ENVIRON["base"], text["b", r, t]
        printf "  %s%s at HEAD, %s:\n%s", t, where, loc["h", r, t], text["h", r, t]
      }
    }
    if (ne > 0) {
      print ""
      print "Declarations of this workspace that changed, joined a surface or left one, grouped by the main theorems whose surface they are on:"
      for (j = 1; j <= ne; j++) {
        e = ents[j]; key = ""
        for (i = 1; i <= nt; i++) if ((order[i], e) in on) key = key (key == "" ? "" : ", ") order[i]
        if (!(key in group)) keys[++nk] = key
        group[key] = group[key] "    " desc[e] "\n"
      }
      for (k = 1; k <= nk; k++) printf "  On %s:\n%s", keys[k], group[keys[k]]
    }
    if (nde > 0) {
      print ""
      print "Declarations of the toolchain or packages that changed, grouped by the main theorems whose surface they are on:"
      for (j = 1; j <= nde; j++) {
        e = dents[j]; key = ""
        for (i = 1; i <= nt; i++) if ((order[i], e) in depon) key = key (key == "" ? "" : ", ") order[i]
        if (!(key in dgroup)) dkeys[++ndk] = key
        dgroup[key] = dgroup[key] "    " ddesc[e] "\n"
      }
      for (k = 1; k <= ndk; k++) printf "  On %s:\n%s", dkeys[k], dgroup[dkeys[k]]
    }
  }' "$work/axioms" "$work/b.c" "$work/h.c" "$work/b.s" "$work/h.s"

if [[ -n $nobase ]]; then
  echo
  echo "$base did not build, so nothing was compared: read each statement and its surface. The last lines of the build:"
  tail -n 15 "$work/base.log"
fi
