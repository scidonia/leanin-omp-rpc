import OmpRpc.Session
import OmpRpc.Spawn
import OmpRpcTransport.LeanIn.Child
import LeanIn.Runtime.Basic
import LeanIn.Sched.Executor

/-!
# Three questions

One executable that drives a real multi-prompt `omp` session through the `OmpRpc` library
and the LeanIn child transport: one child, one long-lived session, three prompts in
sequence, each answer printed as its message arrives, followed by a clean drain and typed
exit.

The demo is not a gate member because running it drives a live model. It lives outside
`tests/` and outside the default build target; only its build is checked.
-/

/-- Capture an async computation's typed failure as a value, keeping only `IO.Error` in the
outer channel. Own mirror of the private helper in `OmpRpcTransport.LeanIn.Child`. -/
private def captureError {ε α : Type} (a : LeanIn.Task.EAsync ε α) :
    LeanIn.Task.EAsync IO.Error (Except ε α) :=
  ⟨fun k ctx => a.step (fun r ctx' => k (.ok r) ctx') ctx⟩

/-- Print one line to stdout and flush it, so answers appear as they arrive rather than at
exit. -/
private def sayIO (line : String) : IO Unit := do
  let stdout ← IO.getStdout
  stdout.putStrLn line
  stdout.flush

/-- The text of an assistant message's `.text` content blocks, in list order. -/
private def assistantText (message : AssistantMessage) : String :=
  String.join (message.content.filterMap fun
    | .text content => some content.text
    | _ => none)

/-- Print each delivered assistant message's text immediately. -/
private def reportDelivered (index : Nat) (events : List SessionEvent) : IO Unit := do
  for event in events do
    match event with
    | .messageDelivered _ (.assistant message) =>
        let text := assistantText message
        if !text.isEmpty then
          sayIO s!"A{index}: {text}"
    | _ => pure ()

private def settledIn (events : List SessionEvent) : Bool :=
  events.any fun event =>
    match event with
    | .settled => true
    | _ => false

/-- Pump the session until the settlement event arrives, printing assistant answers as they
are delivered. A decode failure is recoverable and intake continues. -/
async def settleLoop (ops : HookInterface) (index : Nat)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  let pumped : SessionPump × SessionDriverState :=
    await (Session.pump.run ops state)
  match pumped.1 with
  | .eof =>
      throw (.readFailed s!"end of stream before question {index} settled")
  | .parseError _ =>
      let state := pumped.2
      recurse
  | .line events _ =>
      reportDelivered index events
      if settledIn events then
        return pumped.2
      else
        let state := pumped.2
        recurse

/-- Print one question, submit it non-blockingly, and pump until it settles. -/
async def ask (ops : HookInterface) (index : Nat) (question : String)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  sayIO s!"Q{index}: {question}"
  let next : SessionDriverState :=
    await (Session.send.run ops state
      (.prompt { message := question, images := none, streamingBehavior := none }))
  let settled : SessionDriverState := await (settleLoop.run ops index next)
  return settled

private def questionOne : String :=
  "What is the capital of France? Answer in one short sentence."

private def questionTwo : String :=
  "What sound does a cow make? Answer in one short sentence."

private def questionThree : String :=
  "What do the previous two questions have in common? Answer in one short sentence."

/-- Lift one `HookInterface` callback into the `IO.Error`-failing-as-value task layer. -/
private def hookEAsync {α : Type}
    (register : (α → IO Unit) → (IO.Error → IO Unit) → IO Unit) :
    LeanIn.Task.EAsync IO.Error α :=
  ⟨fun k ctx => register
    (fun v => k (.ok v) ctx)
    (fun e => k (.error e) ctx)⟩

/-- One child, one session: handshake, three prompts in sequence (the third only answerable
because the session carried the first two), clean drain and teardown. -/
async def drive (ops : HookInterface) : UInt32 raises SessionError := do
  let state0 : SessionDriverState := await (Session.handshake.run ops)
  let state1 : SessionDriverState := await (ask.run ops 1 questionOne state0)
  let state2 : SessionDriverState := await (ask.run ops 2 questionTwo state1)
  let state3 : SessionDriverState := await (ask.run ops 3 questionThree state2)
  let _torn : SessionDriverState :=
    await (Session.teardown.run ops 10000 state3)
  return 0

/-- Build the hooks over default spawn options (program `omp`, new session, default model),
run the drive machine on a single-worker executor, and exit 0 on success or nonzero with a
diagnostic on any typed failure or outer `IO.Error`. The child is reaped on every program
exit through an `Async.finally` finalizer — the same shape as the transport's own
`runSession` runner — instead of a hand-rolled error-path terminate. -/
def main (args : List String) : IO UInt32 := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push ({ model := args.head? } : SpawnOptions)
  let sessionProg : LeanIn.Task.EAsync IO.Error (Except SessionError UInt32) :=
    captureError (drive hooks)
  let terminateFinalizer : LeanIn.Task.Async Unit :=
    ⟨fun k ctx => (hookEAsync hooks.terminateFn).step (fun r ctx' =>
      match r with
      | .ok () => k () ctx'
      | .error ioErr => throw ioErr) ctx⟩
  let prog : LeanIn.Task.EAsync IO.Error (Except SessionError UInt32) :=
    LeanIn.Task.Async.«finally» sessionProg terminateFinalizer
  match ← LeanIn.Runtime.run executor prog with
  | .ok (.ok code) => pure code
  | .ok (.error err) =>
      sayIO s!"error: {repr err}"
      pure 1
  | .error ioErr =>
      IO.eprintln s!"error: {ioErr}"
      pure 1
