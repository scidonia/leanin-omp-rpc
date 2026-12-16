import OmpRpc.Session
import OmpRpc.Spawn
import OmpRpcTransport.LeanIn.Child
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Net
import LeanIn.Sched.Executor
import LeanIn.Net.Pipe
import LeanIn.Async

/-!
# Three questions

One executable that drives a real multi-prompt `omp` session through the `OmpRpc` library
and the LeanIn child transport: one child, one long-lived session, three prompts in
sequence, each question and answer printed through the adopted self-stdout connection as
its message arrives, followed by a clean drain and typed exit.

The demo is not a gate member because running it drives a live model. It lives outside
`tests/` and outside the default build target; only its build is checked.
-/

/-- Capture an async computation's typed failure as a value, keeping only `IO.Error` in the
outer channel. Own mirror of the private helper in `OmpRpcTransport.LeanIn.Child`. -/
private def captureError {ε α : Type} (a : LeanIn.Task.EAsync ε α) :
    LeanIn.Task.EAsync IO.Error (Except ε α) :=
  ⟨fun k ctx => a.step (fun r ctx' => k (.ok r) ctx') ctx⟩

/-- Write text as a flushed whole-send to the adopted stdout connection. -/
private def writeOn (conn : LeanIn.Runtime.Conn) (text : String) :
    LeanIn.Task.EAsync IO.Error Unit := do
  let stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn :=
    LeanIn.Net.Pipe.connectedStream
  let bytes : ByteArray := text.toUTF8
  let accepted ← stream.write conn bytes
  if accepted != bytes.size then
    throw (IO.userError s!"stdout write accepted {accepted} of {bytes.size} bytes")
  let _ ← stream.flush conn
  pure ()

/-- Write one line as a flushed whole-send to the adopted stdout connection. -/
private def sayOn (conn : LeanIn.Runtime.Conn) (line : String) :
    LeanIn.Task.EAsync IO.Error Unit :=
  writeOn conn (line ++ "\n")

/-- The text of an assistant message's `.text` content blocks, in list order. -/
private def assistantText (message : AssistantMessage) : String :=
  String.join (message.content.filterMap fun
    | .text content => some content.text
    | _ => none)

/-- Write each delivered assistant message's text through the adopted stdout connection as
its own flushed line. -/
private def reportDelivered (conn : LeanIn.Runtime.Conn) (index : Nat)
    (events : List SessionEvent) : LeanIn.Task.EAsync IO.Error Unit := do
  for event in events do
    match event with
    | .messageDelivered _ (.assistant message) =>
        let text := assistantText message
        if !text.isEmpty then
          let _ ← sayOn conn s!"A{index}: {text}"
          pure ()
    | _ => pure ()

private def settledIn (events : List SessionEvent) : Bool :=
  events.any fun event =>
    match event with
    | .settled => true
    | _ => false

/-- Pump the session until the settlement event arrives, writing assistant answers through
the adopted stdout connection as they are delivered. A decode failure is recoverable and
intake continues. -/
async def settleLoop (ops : HookInterface) (push : LeanIn.Task.Item → BaseIO Unit)
    (outConn : LeanIn.Runtime.Conn) (index : Nat) (state : SessionDriverState) :
    SessionDriverState raises SessionError := do
  let pumped : SessionPump × SessionDriverState :=
    await (Session.pump.run ops state)
  match pumped.1 with
  | .eof =>
      throw (.readFailed s!"end of stream before question {index} settled")
  | .parseError _ =>
      let state := pumped.2
      recurse
  | .line events _ =>
      let sent : Except IO.Error Unit :=
        await (LeanIn.Async.awaitOp push (reportDelivered outConn index events))
      match sent with
      | .error ioErr =>
          throw (.hookFailed s!"stdout delivery failed: {ioErr}")
      | .ok () =>
          if settledIn events then
            return pumped.2
          else
            let state := pumped.2
            recurse

/-- Write one question through the adopted stdout connection, submit it non-blockingly, and
pump until it settles. -/
async def ask (ops : HookInterface) (push : LeanIn.Task.Item → BaseIO Unit)
    (outConn : LeanIn.Runtime.Conn) (index : Nat) (question : String)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  let asked : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp push (sayOn outConn s!"Q{index}: {question}"))
  match asked with
  | .error ioErr =>
      throw (.hookFailed s!"stdout question write failed: {ioErr}")
  | .ok () =>
      let next : SessionDriverState :=
        await (Session.send.run ops state
          (.prompt { message := question, images := none, streamingBehavior := none }))
      let settled : SessionDriverState :=
        await (settleLoop.run ops push outConn index next)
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

/-- One child, one session: adopt this process's own stdout under the carrier machinery,
handshake, three prompts in sequence (the third only answerable because the session
carried the first two), clean drain and teardown. -/
async def drive (ops : HookInterface) (push : LeanIn.Task.Item → BaseIO Unit) :
    UInt32 raises SessionError := do
  let outResult : Except IO.Error LeanIn.Runtime.Conn :=
    await (LeanIn.Async.awaitOp push LeanIn.Runtime.selfStdout)
  match outResult with
  | .error ioErr =>
      throw (.hookFailed s!"stdout adoption failed: {ioErr}")
  | .ok outConn =>
      let outTyped : LeanIn.Runtime.Conn := outConn
      let state0 : SessionDriverState := await (Session.handshake.run ops)
      let state1 : SessionDriverState :=
        await (ask.run ops push outTyped 1 questionOne state0)
      let state2 : SessionDriverState :=
        await (ask.run ops push outTyped 2 questionTwo state1)
      let state3 : SessionDriverState :=
        await (ask.run ops push outTyped 3 questionThree state2)
      let _torn : SessionDriverState :=
        await (Session.teardown.run ops 10000 state3)
      return 0

/-- Build the hooks over default spawn options (program `omp`, new session, default model),
run the drive machine under a carrier loop on a single-worker executor, and exit 0 on
success or nonzero with a diagnostic on any typed failure or outer `IO.Error`. The child
is reaped on every program exit through an `Async.finally` finalizer — the same shape as
the transport's own `runSession` runner. -/
def main (args : List String) : IO UInt32 := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push ({ model := args.head? } : SpawnOptions)
  let sessionProg : LeanIn.Task.EAsync IO.Error (Except SessionError UInt32) :=
    captureError (drive hooks push)
  let terminateFinalizer : LeanIn.Task.Async Unit :=
    ⟨fun k ctx => (hookEAsync hooks.terminateFn).step (fun r ctx' =>
      match r with
      | .ok () => k () ctx'
      | .error ioErr => throw ioErr) ctx⟩
  let prog : LeanIn.Task.EAsync IO.Error (Except SessionError UInt32) :=
    LeanIn.Task.Async.«finally» sessionProg terminateFinalizer
  match ← LeanIn.Runtime.withCarrierLoop fun lp =>
      LeanIn.Runtime.runOn lp executor prog with
  | .ok (.ok code) => pure code
  | .ok (.error err) =>
      IO.println s!"error: {repr err}"
      pure 1
  | .error ioErr =>
      IO.eprintln s!"error: {ioErr}"
      pure 1
