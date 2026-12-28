-- Fixed by deputy (spec §7.4). The gate checks it is unchanged. lake never
-- builds it: the gate runs it with `lake env lean --run Gate/Check.lean`.
import Lean
open Lean

/-- One line of input: a theorem the translator generated, the statement it
must prove, and the model constants the statement is applied to. -/
structure Expected where
  thm : Name
  statement : Name
  models : Array Name

def parseExpected (line : String) : Except String Expected := do
  let j ← Json.parse line
  let thm ← j.getObjValAs? String "theorem"
  let statement ← j.getObjValAs? String "statement"
  let models ← j.getObjValAs? (Array String) "models"
  return { thm := thm.toName, statement := statement.toName,
           models := models.map String.toName }

def allowedAxioms : Array Name := #[``propext, ``Classical.choice, ``Quot.sound]

def moduleOf (env : Environment) (n : Name) : Option Name :=
  (env.getModuleIdxFor? n).bind fun i => env.header.moduleNames[i.toNat]?

/-- Whether `n` was declared in an agent's file: under `Models` or `Proofs`. -/
def isAgents (env : Environment) (n : Name) : Bool :=
  match moduleOf env n with
  | some m => (`Models).isPrefixOf m || (`Proofs).isPrefixOf m
  | none => false

/-- What is wrong with the model `m` and the agent's constants it uses: the
compiled code the server runs must be the code that was proven, so none may
be unsafe, opaque, an axiom, `implemented_by` or `extern`. -/
def modelProblems (env : Environment) (m : Name) : Array String := Id.run do
  let mut problems : Array String := #[]
  let mut seen : NameSet := {}
  let mut todo : Array Name := #[m]
  while h : todo.size > 0 do
    let n := todo[todo.size - 1]
    todo := todo.pop
    if seen.contains n then continue
    seen := seen.insert n
    let some info := env.find? n | continue
    let used := s!"{n}{if n == m then "" else s!", which the model {m} uses,"}"
    match info with
    | .defnInfo d =>
      unless d.safety == .safe do problems := problems.push s!"{used} is not safe"
    | .thmInfo _ | .inductInfo _ | .ctorInfo _ | .recInfo _ => pure ()
    | _ => problems := problems.push s!"{used} is an axiom, an opaque or a quotient constant"
    if (Compiler.implementedByAttr.getParam? env n).isSome then
      problems := problems.push s!"{used} uses implemented_by"
    if isExtern env n then
      problems := problems.push s!"{used} is extern"
    for c in info.getUsedConstantsAsSet do
      if isAgents env c && !seen.contains c then todo := todo.push c
  return problems

def check (env : Environment) (e : Expected) : IO Json := do
  let mut problems : Array String := #[]
  match env.find? e.thm with
  | some (.thmInfo info) =>
    let expected := mkAppN (mkConst e.statement) (e.models.map mkConst)
    unless info.type == expected do
      problems := problems.push
        s!"{e.thm} does not have the generated type: {e.statement} applied to the models"
  | some _ => problems := problems.push s!"{e.thm} is not a theorem"
  | none => problems := problems.push s!"{e.thm} does not exist"
  match env.find? e.statement with
  | some (.defnInfo _) =>
    unless moduleOf env e.statement == some `Generated.Statements do
      problems := problems.push s!"{e.statement} is not declared in Generated.Statements"
  | _ => problems := problems.push s!"{e.statement} is not a definition"
  for m in e.models do
    match env.find? m with
    | some (.defnInfo _) => problems := problems ++ modelProblems env m
    | some _ => problems := problems.push s!"the model {m} is not a definition"
    | none => problems := problems.push s!"the model {m} does not exist"
  let mut axioms : Array Name := #[]
  if env.contains e.thm then
    let (found, _) ← (collectAxioms e.thm : CoreM (Array Name)).toIO
      { fileName := "Gate/Check.lean", fileMap := default } { env }
    axioms := found
  let extra := axioms.filter (!allowedAxioms.contains ·)
  return Json.mkObj [
    ("theorem", toJson e.thm.toString),
    ("axioms", toJson (axioms.map Name.toString)),
    ("extraAxioms", toJson (extra.map Name.toString)),
    ("problems", toJson problems)]

def main : IO UInt32 := do
  initSearchPath (← findSysroot)
  let input ← (← IO.getStdin).readToEnd
  let lines := input.splitOn "\n" |>.filter (· ≠ "")
  let expected ← lines.mapM fun line => IO.ofExcept (parseExpected line)
  let env ← importModules #[{ module := `Generated.Theorems }] {}
  for e in expected do
    IO.println (← check env e).compress
  return 0
