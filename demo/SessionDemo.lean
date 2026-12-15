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

/-- Lift a plain `IO` action into the `IO.Error` failing-as-value monad. Own mirror of the
private helper in `OmpRpcTransport.LeanIn.Child`. -/
private def ioAct {α : Type} (act : IO α) : LeanIn.Task.EAsync IO.Error α :=
  LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO act)

/-- Capture an async computation's typed failure as a value, keeping only `IO.Error` in the
outer channel. Own mirror of the private helper in `OmpRpcTransport.LeanIn.Child`. -/
private def captureError {ε α : Type} (a : LeanIn.Task.EAsync ε α) :
    LeanIn.Task.EAsync IO.Error (Except ε α) :=
  ⟨fun k ctx => a.step (fun r ctx' => k (.ok r) ctx') ctx⟩

/-- Print one line to stdout and flush it, so answers appear as they arrive rather than at
exit. -/
private def say (line : String) : LeanIn.Task.EAsync IO.Error Unit :=
  ioAct do
    let stdout ← IO.getStdout
    stdout.putStrLn line
    stdout.flush

/-- The text of an assistant message's `.text` content blocks, in list order. -/
private def assistantText (message : AssistantMessage) : String :=
  String.join (message.content.filterMap fun
    | .text content => some content.text
    | _ => none)

/-- Print each delivered assistant message's text immediately, and report whether the event
list closed the settlement stretch. -/
private partial def printDelivered (index : Nat) (events : List SessionEvent)
    (settled : Bool) : LeanIn.Task.EAsync IO.Error Bool := do
  match events with
  | [] => pure settled
  | event :: rest =>
      match event with
      | .settled => printDelivered index rest true
      | .messageDelivered _ (.assistant message) =>
          let text := assistantText message
          if text.isEmpty then
            printDelivered index rest settled
          else do
            say s!"A{index}: {text}"
            printDelivered index rest settled
      | _ => printDelivered index rest settled

/-- Pump the session until the settlement event arrives, printing assistant answers as they
are delivered. A decode failure is recoverable and intake continues; EOF before settlement
is an outer `IO.Error` so the capture wrapper reaps the child. -/
private partial def settleLoop (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error))
    (index : Nat) (state : SessionDriverState) :
    LeanIn.Task.EAsync IO.Error (Except SessionError SessionDriverState) := do
  match ← Session.pump hooks state with
  | .error err => pure (.error err)
  | .ok (.eof, _) =>
      throw (IO.userError s!"end of stream before question {index} settled")
  | .ok (.parseError _, state') => settleLoop hooks index state'
  | .ok (.line events _, state') =>
      if ← printDelivered index events false then
        pure (.ok state')
      else
        settleLoop hooks index state'

/-- Print one question, submit it non-blockingly, and pump until it settles. -/
private def ask (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) (index : Nat)
    (question : String) (state : SessionDriverState) :
    LeanIn.Task.EAsync IO.Error (Except SessionError SessionDriverState) := do
  say s!"Q{index}: {question}"
  match ← Session.send hooks state
      (.prompt { message := question, images := none, streamingBehavior := none }) with
  | .error err => pure (.error err)
  | .ok state' => settleLoop hooks index state'

/-- Report a typed failure and reap the child before returning a nonzero exit code. -/
private def typedFailure (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error))
    (stage : String) (err : SessionError) : LeanIn.Task.EAsync IO.Error UInt32 := do
  say s!"error: {stage}: {repr err}"
  hooks.terminate
  pure 1

private def questionOne : String :=
  "What is the capital of France? Answer in one short sentence."

private def questionTwo : String :=
  "What sound does a cow make? Answer in one short sentence."

private def questionThree : String :=
  "What do the previous two questions have in common? Answer in one short sentence."

/-- One child, one session: handshake, three prompts in sequence (the third only answerable
because the session carried the first two), clean drain and teardown. -/
private def drive (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) :
    LeanIn.Task.EAsync IO.Error UInt32 := do
  match ← Session.handshake hooks with
  | .error err => typedFailure hooks "handshake" err
  | .ok state0 =>
      match ← ask hooks 1 questionOne state0 with
      | .error err => typedFailure hooks "question 1" err
      | .ok state1 =>
          match ← ask hooks 2 questionTwo state1 with
          | .error err => typedFailure hooks "question 2" err
          | .ok state2 =>
              match ← ask hooks 3 questionThree state2 with
              | .error err => typedFailure hooks "question 3" err
              | .ok state3 =>
                  match ← Session.teardown hooks 10000 state3 with
                  | .error err => typedFailure hooks "teardown" err
                  | .ok _ => pure 0

/-- Build the hooks over default spawn options (program `omp`, new session, default model),
run the drive program on a single-worker executor, and exit 0 on success or nonzero with a
diagnostic on any typed failure or outer `IO.Error`. -/
def main (args : List String) : IO UInt32 := do
  let hooks ← makeHooks ({ model := args.head? } : SpawnOptions)
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let prog : LeanIn.Task.EAsync IO.Error UInt32 := do
    match ← captureError (drive hooks) with
    | .ok code => pure code
    | .error ioErr =>
        match ← captureError hooks.terminate with
        | .ok () => throw ioErr
        | .error reapErr => throw reapErr
  match ← LeanIn.Runtime.run executor prog with
  | .ok code => pure code
  | .error ioErr =>
      IO.eprintln s!"error: {ioErr}"
      pure 1
