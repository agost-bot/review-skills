import Lean
open Lean Elab Command Meta

/-!
Commands for `lean-surface.sh`. Each prints tab-separated lines to standard output.

`#human_review_surface T` prints the trusted surface of theorem `T`: what its statement means.

* `T <theorem> <module> <first line> <last line>` for the theorem.
* `D <theorem> <kind> <name> <module> <first line> <last line>` for each declaration of this
  workspace that the statement mentions. The command follows the bodies of definitions and the
  constructors of inductive types, to the end. It does not follow proofs.
* `M <theorem>` if `T` does not exist.

`#human_review_axioms T` prints `A <theorem> <axiom>` for each axiom that `T` depends on, other
than `propext`, `Classical.choice` and `Quot.sound`.

Line numbers are 0 when Lean has no source position for the declaration.
-/

namespace HumanReview

/-- The constants that a declaration's meaning uses: the type, the body of a definition and the
constructors of an inductive type. A theorem's proof does not change what it means. -/
def uses (env : Environment) (c : Name) : List Name :=
  match env.find? c with
  | some (.defnInfo d) => d.type.getUsedConstants.toList ++ d.value.getUsedConstants.toList
  | some (.inductInfo i) =>
    i.type.getUsedConstants.toList ++ i.ctors.flatMap fun k =>
      match env.find? k with
      | some ck => ck.type.getUsedConstants.toList
      | none => []
  | some (.ctorInfo k) => k.induct :: k.type.getUsedConstants.toList
  | some (.thmInfo _) => []
  | some ci => ci.type.getUsedConstants.toList
  | none => []

/-- Every constant that the statement of `thm` depends on, followed through `uses`. -/
partial def surface (env : Environment) (thm : Name) : NameSet :=
  let rec go (todo : List Name) (seen : NameSet) : NameSet :=
    match todo with
    | [] => seen
    | c :: rest => if seen.contains c then go rest seen else go (uses env c ++ rest) (seen.insert c)
  match env.find? thm with
  | some ci => go ci.type.getUsedConstants.toList {}
  | none => {}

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

/-- Is `c` a declaration a person writes, so that it belongs in the list? Constructors,
recursors, projections, matchers and other declarations that Lean makes are left out: their
inductive type or definition is in the list. -/
def shown (env : Environment) (c : Name) : Bool :=
  !c.isInternal && !isAuxRecursor env c && !isNoConfusion env c && !isMatcherCore env c &&
  (env.getProjectionFnInfo? c).isNone &&
  match env.find? c with
  | some (.defnInfo _) | some (.opaqueInfo _) | some (.inductInfo _) | some (.axiomInfo _) => true
  | _ => false

/-- Is `mod` from this workspace, not from the Lean toolchain or a package that Lake fetched? -/
def ownModule (mod : Name) : IO Bool := do
  let sysroot := ((← IO.appDir).parent.getD "/").normalize.toString
  let olean := (← findOLean mod).normalize.toString
  return !olean.startsWith sysroot && (olean.splitOn "/.lake/packages/").length == 1

/-- The module that declares `c`, if it is not the current file. -/
def moduleOf (env : Environment) (c : Name) : Option Name :=
  (env.getModuleIdxFor? c).map fun idx => env.allImportedModuleNames[idx.toNat]!

/-- The first and last source line of `c`, or `(0, 0)`. -/
def linesOf (c : Name) : CommandElabM (Nat × Nat) := do
  match ← liftCoreM (findDeclarationRanges? c) with
  | some r => return (r.range.pos.line, r.range.endPos.line)
  | none => return (0, 0)

elab "#human_review_surface " id:ident : command => do
  let env ← getEnv
  let thm := id.getId
  match env.find? thm, moduleOf env thm with
  | some _, some thmMod =>
    let (a, b) ← linesOf thm
    IO.println s!"T\t{thm}\t{thmMod}\t{a}\t{b}"
    let names := (surface env thm).toList.toArray.qsort (·.toString < ·.toString)
    let mut own : Std.HashMap Name Bool := {}
    for c in names do
      if !shown env c then continue
      let some mod := moduleOf env c | continue
      let isOwn ← match own[mod]? with
        | some v => pure v
        | none => do
          let v ← ownModule mod
          own := own.insert mod v
          pure v
      if !isOwn then continue
      let some ci := env.find? c | continue
      let (a, b) ← linesOf c
      -- Lean makes some declarations without source lines, such as `T.ctorIdx` for an inductive
      -- type `T`, or `f.go` for a `where` helper of `f`. Their parent is on the list.
      if a == 0 && env.contains c.getPrefix then continue
      IO.println s!"D\t{thm}\t{kind ci}\t{c}\t{mod}\t{a}\t{b}"
  | _, _ => IO.println s!"M\t{thm}"

elab "#human_review_axioms " id:ident : command => do
  let thm := id.getId
  if !(← getEnv).contains thm then
    IO.println s!"M\t{thm}"
    return
  let standard := [``propext, ``Classical.choice, ``Quot.sound]
  for ax in ← liftCoreM (collectAxioms thm) do
    if !standard.contains ax then
      IO.println s!"A\t{thm}\t{ax}"

end HumanReview
