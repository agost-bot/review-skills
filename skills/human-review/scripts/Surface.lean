import Lean
open Lean Elab Command Meta

/-!
Commands for `lean-surface.sh`. Each prints tab-separated lines to standard output. A file is
the absolute path of a module's source, as Lake's `LEAN_SRC_PATH` finds it, or `?`. Line numbers
are 0 when Lean has no source position for a declaration.

`#human_review_surface T₁ T₂ …` prints the trusted surface of each theorem: what its statement
means. That is the statement and every declaration it mentions, followed through the bodies of
definitions and the constructors of inductive types, to the end, but not through proofs.

* `T <theorem> <file> <first line> <last line> <fingerprint> <kind>` for the theorem. The kind is
  `theorem` unless a declaration of another kind has the theorem's name.
* `S <theorem> <text>` for each line of the statement, as Lean prints it, and `X <theorem> <text>`
  for each line of it with `pp.all`, which shows implicit arguments and instances too.
* `D <theorem> <key> <kind> <name> <place> <first line> <last line> <fingerprint> <own>` for each
  declaration on the surface that a person writes. The key is the full name, which tells two
  `private` declarations of the same name apart. For a declaration of this workspace, `<own>` is
  1 and `<place>` is its file; for one of the toolchain or a package, `<own>` is 0 and `<place>`
  is its module.
* `M <theorem>` if the theorem does not exist.

A fingerprint is a hash of what Lean made of a declaration: its type, the body of a definition
or of an `opaque` declaration, the constructors of an inductive type with the order of a
structure's fields, and the same for each declaration that Lean made and that it uses, such as
a matcher or a `where` helper, to the end. Names of bound variables and binder kinds are left
out, and so are the proofs of theorems. A proof inside the body of a definition counts, unless
Lean moved it into a theorem of its own. The constructors, recursors, `casesOn` and the like,
`noConfusion` and projections of an inductive type count toward the type only, because the type
decides them; a type without a line of its own counts in each fingerprint that reaches it. A
statement's fingerprint covers its type in the same way.

`#human_review_axioms T` prints `A <theorem> <axiom>` for each axiom that `T` depends on, or
`M <theorem>` if `T` does not exist.
-/

namespace HumanReview

/-- The constants that a declaration's meaning uses: the type, the body of a definition or of
an `opaque` declaration, which `#eval` runs unless `implemented_by` names other code, and the
constructors of an inductive type. A theorem's proof does not change what it means. -/
def uses (env : Environment) (c : Name) : List Name :=
  match env.find? c with
  | some (.defnInfo d) => d.type.getUsedConstants.toList ++ d.value.getUsedConstants.toList
  | some (.opaqueInfo d) => d.type.getUsedConstants.toList ++ d.value.getUsedConstants.toList
  | some (.inductInfo i) =>
    i.type.getUsedConstants.toList ++ i.ctors.flatMap fun k =>
      match env.find? k with
      | some ck => ck.type.getUsedConstants.toList
      | none => []
  | some (.ctorInfo k) => k.induct :: k.type.getUsedConstants.toList
  | some (.thmInfo _) => []
  | some ci => ci.type.getUsedConstants.toList
  | none => []

/-- The constants reached from `roots` through `uses`. A constant for which `stop` is true is in
the result but is not followed. -/
partial def reach (env : Environment) (roots : List Name) (stop : Name → Bool := fun _ => false) :
    NameSet :=
  let rec go (todo : List Name) (seen : NameSet) : NameSet :=
    match todo with
    | [] => seen
    | c :: rest =>
      if seen.contains c then go rest seen
      else go (if stop c then rest else uses env c ++ rest) (seen.insert c)
  go roots {}

/-- The kind of a declaration, as a word. -/
def kind : ConstantInfo → String
  | .defnInfo _ => "def"
  | .opaqueInfo _ => "opaque"
  | .inductInfo _ => "inductive"
  | .axiomInfo _ => "axiom"
  | .quotInfo _ => "quot"
  | .thmInfo _ => "theorem"
  | .ctorInfo _ => "constructor"
  | .recInfo _ => "recursor"

/-- The module that declares `c`, if it is not the current file. -/
def moduleOf (env : Environment) (c : Name) : Option Name :=
  (env.getModuleIdxFor? c).map fun idx => env.allImportedModuleNames[idx.toNat]!

/-- The first and last source line of `c`, or `(0, 0)`. -/
def linesOf (c : Name) : CoreM (Nat × Nat) := do
  match ← findDeclarationRanges? c with
  | some r => return (r.range.pos.line, r.range.endPos.line)
  | none => return (0, 0)

/-- Is `c` a declaration a person writes, so that it gets a line of its own? Constructors,
recursors, projections, matchers, theorems and other declarations that Lean makes are folded into
the fingerprint of the declaration that uses them. A `private` declaration gets a line. -/
def shown (env : Environment) (c : Name) : CoreM Bool := do
  if (privateToUserName c).isInternal || isAuxRecursor env c || isNoConfusion env c ||
      isMatcherCore env c || (env.getProjectionFnInfo? c).isSome then
    return false
  match env.find? c with
  | some (.defnInfo _) | some (.opaqueInfo _) | some (.inductInfo _) | some (.axiomInfo _) =>
    -- Lean makes some declarations without source lines, such as `T.ctorIdx` for an inductive
    -- type `T`, `f.go` for a `where` helper of `f`, or a private `m.splitter` for a matcher `m`.
    -- Their parent is a declaration too.
    if (← linesOf c).1 != 0 then return true
    return !(env.contains c.getPrefix || env.contains (privateToUserName c).getPrefix)
  | _ => return false

abbrev HashM := StateT (Std.HashMap Expr UInt64) CoreM

/-- A hash of an expression's structure. Names of bound variables and binder kinds are left
out: they do not change what it means. -/
partial def exprHash (e : Expr) : HashM UInt64 := do
  if let some h := (← get)[e]? then return h
  let h ← match e with
    | .bvar i => pure <| mixHash 1 (hash i)
    | .fvar i => pure <| mixHash 2 (hash i.name)
    | .mvar i => pure <| mixHash 3 (hash i.name)
    | .sort u => pure <| mixHash 4 (hash (toString u))
    | .const n us => pure <| mixHash 5 (mixHash (hash n) (hash (us.map toString)))
    | .app f a => return mixHash 6 (mixHash (← exprHash f) (← exprHash a))
    | .lam _ t b _ => return mixHash 7 (mixHash (← exprHash t) (← exprHash b))
    | .forallE _ t b _ => return mixHash 8 (mixHash (← exprHash t) (← exprHash b))
    | .letE _ t v b _ =>
      return mixHash 9 (mixHash (← exprHash t) (mixHash (← exprHash v) (← exprHash b)))
    -- `hash` of a `Nat` keeps only its last 64 bits.
    | .lit (.natVal n) => pure <| mixHash 10 (hash (toString n))
    | .lit (.strVal s) => pure <| mixHash 11 (hash s)
    | .mdata _ b => exprHash b
    | .proj s i b => return mixHash 12 (mixHash (hash s) (mixHash (hash i) (← exprHash b)))
  modify (·.insert e h)
  return h

/-- A hash of the declaration `c` alone: its kind, universe names, type, the body of a definition
and the constructors of an inductive type, with the names of a structure's fields in order,
which decide what each projection returns. -/
def constHash (env : Environment) (c : Name) : HashM UInt64 := do
  let some ci := env.find? c | return 0
  let mut h := mixHash (hash (kind ci)) (hash ci.levelParams)
  h := mixHash h (← exprHash ci.type)
  match ci with
  | .defnInfo d => h := mixHash h (← exprHash d.value)
  | .opaqueInfo d => h := mixHash h (← exprHash d.value)
  | .inductInfo i =>
    for k in i.ctors do
      if let some ck := env.find? k then
        h := mixHash h (mixHash (hash k) (← exprHash ck.type))
    if let some info := getStructureInfo? env c then
      for f in info.fieldNames do
        h := mixHash h (hash f)
  | _ => pure ()
  return h

/-- The inductive type that decides `c`, if `c` is a constructor, a recursor, a `casesOn` or
the like, a `noConfusion` or a projection of it. -/
def typeOf (env : Environment) (c : Name) : Option Name :=
  match env.find? c with
  | some (.ctorInfo k) => some k.induct
  | some (.recInfo _) => some c.getPrefix
  | _ =>
    if isAuxRecursor env c || isNoConfusion env c || (env.getProjectionFnInfo? c).isSome then
      some c.getPrefix
    else none

/-- The absolute path of the source of `mod`, or `?`. -/
def sourceOf (mod : Name) : IO String := do
  match ← (← getSrcSearchPath).findWithExt "lean" mod with
  | some f => return (← IO.FS.realPath f).toString
  | none => return "?"

/-- Is `mod` from this workspace, not from the Lean toolchain or a package that Lake fetched? -/
def ownModule (mod : Name) : IO Bool := do
  let sysroot := ((← IO.appDir).parent.getD "/").normalize.toString
  let olean := (← findOLean mod).normalize.toString
  return !olean.startsWith sysroot && (olean.splitOn "/.lake/packages/").length == 1

/-- Where `mod` is: its source file if it is of this workspace, else its name. -/
def placeOf (cache : IO.Ref (Std.HashMap Name (String × Bool))) (mod : Name) :
    IO (String × Bool) := do
  if let some p := (← cache.get)[mod]? then return p
  let p ← if ← ownModule mod then pure (← sourceOf mod, true) else pure (mod.toString, false)
  cache.modify (·.insert mod p)
  return p

/-- The declarations that Lean made and that `roots` reach, the way that the fingerprint of
`self` counts them: through declarations that Lean made, up to those that `lined` has. A
constructor, recursor or projection of another inductive type counts through that type: not at
all if `lined` has the type, else as the type itself, such as a structure whose name starts with
`_`. This depends on the definitions alone, not on the rest of the surface. -/
partial def made (env : Environment) (lined : NameSet) (self : Name) (roots : List Name) :
    Array Name :=
  let rec go (todo : List Name) (seen : NameSet) : NameSet :=
    match todo with
    | [] => seen
    | c :: rest =>
      if seen.contains c || lined.contains c then go rest seen
      else match typeOf env c with
        | some t =>
          if t == self then go (uses env c ++ rest) (seen.insert c)
          else if lined.contains t then go rest seen
          else go (t :: rest) seen
        | none => go (uses env c ++ rest) (seen.insert c)
  (go roots {}).toArray.qsort (·.toString < ·.toString)

elab "#human_review_surface " ids:ident+ : command => liftTermElabM do
  let env ← getEnv
  let places ← IO.mkRef {}
  let shallow ← IO.mkRef ({} : Std.HashMap Name UInt64)
  let hashes ← IO.mkRef ({} : Std.HashMap Expr UInt64)
  -- The hash of declaration `c` alone, with the caches shared by all theorems.
  let hashOf (c : Name) : MetaM UInt64 := do
    if let some h := (← shallow.get)[c]? then return h
    let (h, cache) ← (constHash env c).run (← hashes.get)
    hashes.set cache
    shallow.modify (·.insert c h)
    return h
  for id in ids do
    let thm := id.getId
    let (some ci, some thmMod) := (env.find? thm, moduleOf env thm)
      | IO.println s!"M\t{thm}"
    let names := (reach env ci.type.getUsedConstants.toList).toArray.qsort (·.toString < ·.toString)
    let mut lined : Array Name := #[]
    let mut isLined : NameSet := {}
    for c in names do
      if ← shown env c then
        lined := lined.push c
        isLined := isLined.insert c
    let fold (start : UInt64) (self : Name) (roots : List Name) : MetaM UInt64 := do
      let mut h := start
      for c in made env isLined self roots do
        h := mixHash h (mixHash (hash c) (← hashOf c))
      return h
    let (stmt, cache) ← (exprHash ci.type).run (← hashes.get)
    hashes.set cache
    let stmt ← fold (mixHash (hash ci.levelParams) stmt) thm ci.type.getUsedConstants.toList
    let (a, b) ← linesOf thm
    IO.println s!"T\t{thm}\t{(← placeOf places thmMod).1}\t{a}\t{b}\t{stmt}\t{kind ci}"
    for line in (toString (← ppExpr ci.type)).splitOn "\n" do
      IO.println s!"S\t{thm}\t{line}"
    for line in (toString (← withOptions (pp.all.set · true) (ppExpr ci.type))).splitOn "\n" do
      IO.println s!"X\t{thm}\t{line}"
    for c in lined do
      let some cc := env.find? c | continue
      let fp ← fold (← hashOf c) c (uses env c)
      let (place, own) ← match moduleOf env c with
        | some mod => placeOf places mod
        | none => pure ("?", false)
      let (a, b) ← linesOf c
      let k := if isPrivateName c then s!"private {kind cc}" else kind cc
      IO.println s!"D\t{thm}\t{c}\t{k}\t{privateToUserName c}\t{place}\t{a}\t{b}\t{fp}\t{if own then 1 else 0}"

elab "#human_review_axioms " id:ident : command => do
  let thm := id.getId
  if !(← getEnv).contains thm then
    IO.println s!"M\t{thm}"
    return
  for ax in ← liftCoreM (collectAxioms thm) do
    IO.println s!"A\t{thm}\t{ax}"

end HumanReview
