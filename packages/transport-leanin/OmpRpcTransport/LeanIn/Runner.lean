import OmpRpc.Session
import OmpRpc.Spawn
import OmpRpcTransport.LeanIn.Child
import LeanIn.Runtime.Basic
import LeanIn.Sched.Executor
import LeanIn.Async

/-!
# Executable scaffold

The shared carrier-loop scaffold for executables that drive an `OmpRpc.Session` machine
over the LeanIn child transport.

## Public names

- `runExecutable (plan : SpawnPlan) (drive : HookInterface → (LeanIn.Task.Item →
  BaseIO Unit) → LeanIn.Task.EAsync SessionError UInt32) : IO UInt32` — the top-level
  entry for a session executable. It builds the hooks for `plan` with `makeHooks`, creates
  the single-worker LeanIn executor (`LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1`)
  and its shared push route (`LeanIn.Runtime.sharedPush`), and supplies the resulting
  hooks and push to `drive` to obtain the session program. The program runs on the
  carrier loop for its whole lifetime, so self-stdio connections adopted inside `drive`
  remain valid until the program settles. A top-level `finally do` finalizer awaits
  `ops.terminate` through `LeanIn.Async.awaitOp push` on every exit path of the program,
  reaping the child before the carrier loop releases; a terminate failure surfaces as an
  outer `IO.Error` that wins over the body result. A typed `SessionError` result and an
  outer `IO.Error` failure are each reported to stderr only with exit status 1, keeping
  stdout byte-exact for the executable's own transcript, while a successful session
  returns the exit code `drive` produced unchanged.
-/

/-- The executable program as a compiled `async def` machine: a top-level `finally do`
terminate finalizer awaits `ops.terminate` through `awaitOp push` and throws on a reap
failure, while the body awaits the supplied session program through `awaitOp push` and
returns its `Except SessionError UInt32` value. A finalizer failure wins over the body
result on the outer `IO.Error` channel. -/
private async def executableProgram (ops : HookInterface)
    (push : LeanIn.Task.Item → BaseIO Unit)
    (program : LeanIn.Task.EAsync SessionError UInt32) :
    Except SessionError UInt32 := do
  finally do
    let outcome : Except IO.Error Unit :=
      await (LeanIn.Async.awaitOp push ops.terminate)
    match outcome with
    | .ok () => return ()
    | .error ioErr => throw ioErr
  let result : Except SessionError UInt32 :=
    await (LeanIn.Async.awaitOp push program)
  return result

/-- Run a session executable against a child spawned from `plan`: build the hooks, create
the single-worker executor and shared push, run `drive`'s program on the carrier loop with
the terminate finalizer on every exit path, and return the program's success exit code or
exit status 1 with a stderr diagnostic on a typed `SessionError` or outer `IO.Error`. -/
def runExecutable
    (plan : SpawnPlan)
    (drive : HookInterface → (LeanIn.Task.Item → BaseIO Unit) →
      LeanIn.Task.EAsync SessionError UInt32) :
    IO UInt32 := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push plan
  let program : LeanIn.Task.EAsync SessionError UInt32 := drive hooks push
  match ← LeanIn.Runtime.withCarrierLoop fun lp =>
      LeanIn.Runtime.runOn lp executor (executableProgram hooks push program) with
  | .ok (.ok code) => pure code
  | .ok (.error err) =>
      IO.eprintln s!"error: {repr err}"
      pure 1
  | .error ioErr =>
      IO.eprintln s!"error: {ioErr}"
      pure 1
