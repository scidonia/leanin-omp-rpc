import OmpRpc.Spawn

/-! Executed checks for the `OmpRpc.Spawn.refuseRpcFlags` utility. Every check drives the
public `refuseRpcFlags` entry point on a wrapper-shaped argument vector and exits nonzero
on any mismatch. -/

private def check (failures : Nat) (name : String) (ok : Bool) (detail : String := "") :
    IO Nat := do
  if ok then
    IO.println s!"PASS {name}"
    pure failures
  else
    IO.println s!"FAIL {name}: {detail}"
    pure (failures + 1)

private def expectRefusal (failures : Nat) (name : String) (argv : List String)
    (want : SpawnError) : IO Nat := do
  match refuseRpcFlags argv with
  | .error got =>
      check failures name (got == want) s!"want {reprStr want}; got {reprStr got}"
  | .ok () =>
      check failures name false
        s!"want refusal {reprStr want}; accepted argv={repr argv}"

private def expectAccepted (failures : Nat) (name : String) (argv : List String) :
    IO Nat := do
  match refuseRpcFlags argv with
  | .ok () =>
      check failures name true
  | .error got =>
      check failures name false
        s!"want acceptance; refused argv={repr argv} with {reprStr got}"

private def run : IO UInt32 := do
  let mut failures := 0

  -- SP1: an @file token in a wrapper argv is refused with constructor and token bound.
  failures ← expectRefusal failures "SP1 atFileArgument"
    ["omp", "--mode", "rpc", "--no-ui", "@blocked"] (.atFileArgument "@blocked")

  -- SP1 control: renderer-owned --mode and unknown non-refused tokens pass; only
  -- RPC-mode refusals apply, so duplicateFlag must not fire here.
  failures ← expectAccepted failures "SP1 control mode-rpc"
    ["omp", "--mode", "rpc", "--no-ui", "extra-positional"]

  -- SP1 control: a typed --resume target passes; only a bare --resume is refused.
  failures ← expectAccepted failures "SP1 control typed-resume"
    ["omp", "--mode", "rpc", "--resume", "abc123"]

  if failures == 0 then
    IO.println "spawn plan refusal checks: all passed"
    pure 0
  else
    IO.println s!"spawn plan refusal checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
