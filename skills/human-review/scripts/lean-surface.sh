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
# Lake and Lean run in a bubblewrap sandbox, where each copy takes the place of the worktree, at
# the worktree's path, so that an absolute path into the worktree leads into the copy. Besides
# the copy, the sandbox shows only the system's directories and elan with its toolchains, so a
# build fails if it needs a file from anywhere else. Code in a lakefile.lean that only tries to
# read one can go on without it, so the script names the lakefile.lean files. Only the
# script's temporary directory, and Mathlib's cache, can be written, so the worktree and its
# packages stay as they are. Each copy clones the git packages that its lake-manifest.json pins
# from the worktree's checkouts of them, sources only, or Lake fetches them, and builds them from
# scratch with an empty Lake cache and no downloaded builds, except for Mathlib, whose build
# files `lake exe cache get` fetches. Each copy uses the toolchain that its lean-toolchain names.
# The script stops if Lean would read modules or build files from outside the worktree's path and
# the toolchain, if a path package lies outside the worktree's path, if a symlink in the commit
# leads out of the copy, or if the commit has a package-overrides.json.
set -euo pipefail

die() { echo "lean-surface.sh: $*" >&2; exit 1; }

command -v elan >/dev/null || die "elan is missing: the script needs it to build each commit with its own toolchain"
# Inside `lake env`, these pin Lake, Lean and the toolchain of the project there. Clear them, and
# drop the directories of a toolchain from PATH and LD_LIBRARY_PATH, so that `lake` and `lean` are
# elan's and each copy loads its own toolchain's libraries. The script also runs Lake through
# `elan run` with each copy's toolchain.
unset ELAN_TOOLCHAIN LAKE LAKE_HOME LAKE_CONFIG LAKE_OVERRIDE_LEAN LAKE_ARTIFACT_CACHE \
  LAKE_RESTORE_ARTIFACTS LAKE_CACHE_KEY LAKE_CACHE_SERVICE LAKE_CACHE_ARTIFACT_ENDPOINT \
  LAKE_CACHE_REVISION_ENDPOINT LEAN LEAN_AR LEAN_CC LEAN_GITHASH LEAN_PATH LEAN_SRC_PATH LEAN_SYSROOT
toolchains=$(realpath -m -- "${ELAN_HOME:-$HOME/.elan}/toolchains")
# untoolchained <list>: the list without the directories under $toolchains, the directories with
# a `lean` or `lake` that is not elan's, and those with Lean's shared library. A toolchain that
# `elan toolchain link` added lies outside $toolchains.
untoolchained() {
  local d l out=
  IFS=: read -ra ds <<<"$1"
  for d in "${ds[@]}"; do
    l=$(compgen -G "${d:-.}/libleanshared*" | head -n1) || true
    [[ $(realpath -m -- "${d:-.}") == "$toolchains"/* || -n $l ]] && continue
    [[ ( -e ${d:-.}/lean || -e ${d:-.}/lake ) && ! -e ${d:-.}/elan ]] && continue
    out+=${out:+:}$d
  done
  printf '%s' "$out"
}
PATH=$(untoolchained "$PATH")
[[ -z ${LD_LIBRARY_PATH:-} ]] || export LD_LIBRARY_PATH=$(untoolchained "$LD_LIBRARY_PATH")

# What the sandbox of the builds shows besides the copy: the system's directories, elan with its
# toolchains, those that `elan toolchain link` added included, and the resolver's configuration,
# for downloads. Nothing else is there, so a build that needs a file from anywhere else, such as
# an executable's srcDir outside the project, fails.
shown=(--dev /dev --proc /proc)
for d in /usr /bin /sbin /lib /lib32 /lib64 /libx32 /etc /opt /nix /sys /run/current-system; do
  if [[ -L $d ]]; then shown+=(--symlink "$(readlink "$d")" "$d")
  elif [[ -d $d ]]; then shown+=(--ro-bind "$d" "$d"); fi
done
d=$(realpath -m /etc/resolv.conf)
[[ $d == /etc/* || ! -e $d ]] || shown+=(--ro-bind "${d%/*}" "${d%/*}")
elanhome=${ELAN_HOME:-$HOME/.elan}
shown+=(--ro-bind "$elanhome" "$elanhome")
for d in "$elanhome"/* "$elanhome"/toolchains/*; do
  [[ ! -L $d ]] || shown+=(--ro-bind "$(realpath -m -- "$d")" "$(realpath -m -- "$d")")
done
d=$(command -v elan)
[[ $d == "$elanhome"/* ]] || shown+=(--ro-bind "$d" "$d")

[[ $# -eq 2 || $# -ge 4 ]] || die "usage: lean-surface.sh <base-commit> <table.tsv> [<module> <theorem>...]"
base=$1 table=$2
shift 2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

[[ -f lakefile.toml || -f lakefile.lean ]] || die "run this from the root of a Lake project"
top=$(realpath "$(git rev-parse --show-toplevel)")
prefix=$(git rev-parse --show-prefix)
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "unknown commit: $base"
bwrap "${shown[@]}" true 2>/dev/null ||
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

work=$(realpath "$(mktemp -d)")
trap 'rm -rf "$work"' EXIT
[[ $work != "$top" && $work != "$top"/* ]] || die "TMPDIR is inside the repository: point it elsewhere"
mkdir -p "$work/head.own/tmp" "$work/base.own/tmp"
# Mathlib's cache directory, as Mathlib's Cache/IO.lean picks it.
if [[ -n ${MATHLIB_CACHE_DIR+x} ]]; then mcache=$MATHLIB_CACHE_DIR
elif [[ -n ${XDG_CACHE_HOME+x} ]]; then mcache=$XDG_CACHE_HOME/mathlib
else mcache=$HOME/.cache/mathlib; fi
writable=()

# Lake builds both commits from scratch, each in a copy, so that the worktree stays as it is. It
# does not track every file that a module reads, such as one that `include_str` reads, so earlier
# build files could hide a change.

# copy <commit> <name>: check the commit out into $work/<name> through a temporary index, so that
# the repository's index stays as it is, with the commit's own .gitattributes, which can change
# what a file holds once checked out, such as its line endings. Prints the copy's top directory.
copy() {
  local root=$work/$2
  mkdir "$root" && root=$(realpath "$root") &&
    GIT_INDEX_FILE=$work/$2.index git -C "$top" read-tree "$1" &&
    GIT_INDEX_FILE=$work/$2.index git -C "$top" --attr-source="$1" checkout-index -a --prefix="$root/" &&
    echo "$root"
}

# toolchain <side>: the toolchain that the copy's lean-toolchain names, if it has one. elan would
# prefer a directory override of the worktree's path, where the copy sits in the sandbox, so the
# script runs Lake through `elan run` with this toolchain, which also sets ELAN_TOOLCHAIN.
toolchain() {
  local d=$work/$1/$prefix
  d=${d%/}
  while :; do
    if [[ -f $d/lean-toolchain ]]; then
      sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$d/lean-toolchain" | head -n1
      return
    fi
    [[ $d != "$work/$1" ]] || return 0
    d=${d%/*}
  done
}

# run <side> <command>...: run the command in the project directory of the copy $work/<side>, in
# a sandbox that shows what $shown lists, read-only, the copy, which takes the place of the
# worktree, at $top, and $work/<side>.own, which holds the side's temporary files, its Lake cache
# and its probe. Only these two, and what $writable adds, can be written. Neither side sees the
# other's files, so neither build reuses what the other left, and Lake's cache starts empty, so
# that no build restores build files from earlier builds, and Lake downloads no builds of
# packages.
run() {
  local side=$1 tc pin=()
  shift
  tc=$(toolchain "$side")
  [[ -z $tc ]] || { pin=(--setenv ELAN_TOOLCHAIN "$tc"); set -- elan run "$tc" "$@"; }
  bwrap --die-with-parent "${shown[@]}" --bind "$work/$side.own" "$work/$side.own" \
    --bind "$work/$side" "$top" "${writable[@]}" "${pin[@]}" --setenv TMPDIR "$work/$side.own/tmp" \
    --setenv LAKE_CACHE_DIR "$work/$side.own/lake-cache" --setenv LAKE_NO_CACHE true \
    --chdir "$top/$prefix" "$@"
}

# links <side> <commit>: print the first symlink in the commit that leads out of the copy, through
# which the build would read or write files outside it, and fail.
links() {
  local l t
  while IFS= read -r -d '' l; do
    t=$(realpath -m -- "$l")
    [[ $t == "$work/$1" || $t == "$work/$1"/* ]] ||
      { echo "$2 has a symlink, ${l#"$work/$1"/}, that leads out of the project, to $t"; return 1; }
  done < <(find "$work/$1" -type l -print0)
}

# packages <side> <commit>: clone each git package that the copy's lake-manifest.json pins from
# the worktree's checkout of it, if that has the pinned revision: the sources alone, in a
# repository of its own, so that the build reuses no earlier build files. The clone happens in a new directory of $work and moves into the copy only
# when it is complete. Lake fetches the others, and path packages come from the copy.
packages() {
  local side=$1 dir=$work/$1/$prefix pkgs dest name type rev url src new fetched=()
  [[ -f $dir/lake-manifest.json ]] || return 0
  pkgs=$(jq -r '.packagesDir // ".lake/packages"' "$dir/lake-manifest.json")
  dest=$(cd "$dir" && realpath -m -- "$pkgs")
  [[ $dest == "$work/$side"/* ]] || return 0 # paths stops the script
  while IFS=$'\t' read -r name type rev url; do
    [[ $type == git && ! -e $dest/$name && ! -L $dest/$name ]] || continue
    src=$(realpath -m -- "$pkgs/$name")
    new=$(mktemp -d "$work/clone.XXXXXX")
    if git -C "$src" cat-file -e "$rev^{commit}" 2>/dev/null &&
      git clone -q --no-checkout "$src" "$new/$name" 2>/dev/null &&
      git -C "$new/$name" checkout -q --detach "$rev" 2>/dev/null &&
      git -C "$new/$name" remote set-url origin "$url" && mkdir -p "$dest" && mv "$new/$name" "$dest/"; then
      continue
    fi
    fetched+=("$name")
  done < <(jq -r '(.packages // [])[] | [.name, .type, .rev // "", .url // ""] | @tsv' "$dir/lake-manifest.json")
  [[ ${#fetched[@]} -eq 0 ]] ||
    echo "lean-surface.sh: Lake fetches ${fetched[*]} into the copy of $2, which can take long" >&2
}

# paths <side> <commit>: print the first directory outside $top and the toolchain that Lean would
# read modules or build files from, or that a path package of the manifest comes from, and fail.
# A package or build directory there, such as an absolute buildDir or a path package outside the
# project, would make the comparison read files that the commit does not hold.
paths() {
  local out tc r
  out=$(run "$1" lake --keep-toolchain env sh -c 'set -f
    realpath -m -- "$(lean --print-prefix)"
    IFS=:
    for e in $LEAN_PATH $LEAN_SRC_PATH; do [ -z "$e" ] || realpath -m -- "$e"; done
    jq -r "(.packages // [])[] | select(.type == \"path\") | .dir" lake-manifest.json 2>/dev/null |
      while IFS= read -r e; do realpath -m -- "$e"; done' 2>"$work/env.log") ||
    { echo "Lake could not set up the copy of $2:"; cat "$work/env.log"; return 1; }
  tc=$(head -n1 <<<"$out")
  while IFS= read -r r; do
    [[ $r == "$top" || $r == "$top"/* || $r == "$tc"/* ]] ||
      { echo "at $2, the build would read files from $r, outside the project"; return 1; }
  done < <(tail -n +2 <<<"$out")
}

# overrides <side> <commit>: print the first package-overrides.json in the commit, and fail. Lake
# applies one only once a manifest exists, so which packages a build gets can depend on the order
# of Lake's commands, and the comparison would not know which build to trust.
overrides() {
  local f
  f=$(find "$work/$1" -name package-overrides.json -print -quit)
  [[ -z $f ]] || { echo "$2 has ${f#"$work/$1"/}, which can put other packages in place of those of the lakefile and the manifest"; return 1; }
}

# prepare <side> <commit>: get the copy ready to build. Prints why it cannot, and fails.
prepare() {
  local side=$1 dir=$work/$1/$prefix
  links "$side" "$2" || return 1
  overrides "$side" "$2" || return 1
  # elan installs the toolchain outside the sandbox, without running anything from it. The
  # commit names the toolchain, so its binaries run only in the sandbox.
  local tc
  tc=$(toolchain "$side")
  [[ -z $tc ]] || elan toolchain install "$tc" >/dev/null 2>&1 || true
  packages "$side" "$2"
  paths "$side" "$2" || return 1
  if jq -e '(.packages // [])[] | select(.name == "mathlib")' "$dir/lake-manifest.json" >/dev/null 2>&1; then
    mkdir -p "$mcache"
    writable=(--bind "$(realpath "$mcache")" "$(realpath "$mcache")")
    run "$side" lake exe cache get >"$work/cache.log" 2>&1 ||
      echo "lean-surface.sh: lake exe cache get failed in the copy of $2, so Lake builds Mathlib, which takes long" >&2
    writable=()
  fi
}

# probe <side> <module> <output> <command>...: run the commands with the module imported. Paths
# become relative to $top.
probe() {
  local side=$1 module=$2 dest=$3 out
  shift 3
  {
    echo "import $module"
    cat "$here/Surface.lean"
    printf '%s\n' "$@"
  } >"$work/$side.own/Probe.lean"
  out=$(run "$side" lake env lean "$work/$side.own/Probe.lean" 2>&1) || { printf '%s\n' "$out"; return 1; }
  grep -E $'^[TSXDMA]\t' <<<"$out" | root="$top/" awk -F'\t' -v OFS='\t' '
    { for (i = 2; i <= NF; i++) if (index($i, ENVIRON["root"]) == 1) $i = substr($i, length(ENVIRON["root"]) + 1); print }' >"$dest" || true
}
# Both modules count when they differ at either commit.
roles=c
[[ $solution == "$challenge" && $base_solution == "$base_challenge" ]] || roles="c s"
surface="#human_review_surface ${theorems[*]}"

copy HEAD head >/dev/null || die "cannot copy HEAD"
err=$(prepare head HEAD) || die "$err
Review the Lean changes by hand."
log=$(run head lake --keep-toolchain build "+$challenge:olean" "+$solution:olean" 2>&1) || die "lake build failed at HEAD:
$log
The sandbox shows only the copy, the system's directories and the toolchain, so the build also fails when it needs files from anywhere else.
Review the Lean changes by hand."
# Again after the build, in case Lake set up packages then that the first check did not see.
err=$(paths head HEAD) || die "$err
Review the Lean changes by hand."
err=$(probe head "$challenge" "$work/h.c" "$surface") || die "lean failed on the probe of $challenge:
$err"
if [[ $roles != c ]]; then
  err=$(probe head "$solution" "$work/h.s" "$surface") || die "lean failed on the probe of $solution:
$err"
fi
err=$(probe head "$solution" "$work/axioms" "${theorems[@]/#/#human_review_axioms }") ||
  die "lean failed on the axioms of $solution:
$err"

copy "$base" base >/dev/null || die "cannot copy $base"
bdir=$work/base/$prefix
nobase=
if [[ -f $bdir/lakefile.toml || -f $bdir/lakefile.lean ]]; then
  cmp -s lean-toolchain "$bdir/lean-toolchain" ||
    echo "lean-surface.sh: lean-toolchain differs at $base, so elan may fetch it" >&2
  if ! prepare base "$base" >"$work/base.log" ||
    ! run base lake --keep-toolchain build "+$base_challenge:olean" "+$base_solution:olean" >"$work/base.log" 2>&1 ||
    ! paths base "$base" >"$work/base.log"; then
    nobase=1
  elif ! probe base "$base_challenge" "$work/b.c" "$surface" >"$work/base.log" ||
    { [[ $roles != c ]] && ! probe base "$base_solution" "$work/b.s" "$surface" >"$work/base.log"; }; then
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

# Code in a lakefile.lean that tries to read a file outside the project and goes on without it
# builds something else in the sandbox than elsewhere, with no error.
lakefiles=$({ git -C "$top" ls-tree -r --name-only HEAD; git -C "$top" ls-tree -r --name-only "$base"; } |
  grep -E '(^|/)lakefile\.lean$' | sort -u | paste -sd' ') || true
if [[ -n $lakefiles ]]; then
  echo
  echo "Lakefiles with code, at HEAD or $base: $lakefiles. The sandbox hides the files outside the project, so if this code reads one and goes on without it, the builds here differ from yours with no error: check that it reads none."
fi

if [[ -n $nobase ]]; then
  echo
  echo "$base did not build, so nothing was compared: read each statement and its surface. The last lines of the build:"
  tail -n 15 "$work/base.log"
fi
