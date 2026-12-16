import OmpRpc.Session
import OmpRpc.Spawn
import OmpRpc.Wire
import OmpRpcTransport.LeanIn.Child
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Net
import LeanIn.Sched.Executor
import LeanIn.Net.BufReader
import LeanIn.Net.Pipe
import LeanIn.Async

/-!
# Stdio REPL

One executable that reads questions from its own standard input and answers each through one
live `omp` session over the `OmpRpc` library and the LeanIn child transport: one child, one
long-lived session, one `A<n>: <answer>` line printed as each answer arrives, and a clean
settle-guarded teardown on an empty line or end of input. A `> ` prompt precedes each
read of stdin.

The optional first argument is the model pattern passed as `SpawnOptions.model`. A line that
exceeds the read cap or is not valid UTF-8 is a typed read failure with a diagnostic on
stderr and exit 1. An empty line ends the question loop; a whitespace-only line is a
question. On end of input a nonempty remainder is asked as the final question before the
loop ends. Assistant text streams out through the adopted self-stdio stdout connection as
each `text_delta` fragment arrives, and the delivered end frame closes the line (or adds a
corrective line when the streamed text diverged); stdout carries the answer transcript and
the `> ` prompts.

The demo is not a gate member because running it drives a live model. Its build is checked
as a default target of the demo package; its execution is not. Its prompt-and-transcript
stdout contract over a fake child is pinned by `repl_check/run.sh`.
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

/-- Streamed assistant text accumulated per message id within the current question. -/
private structure StreamState where
  /-- Accumulated `text_delta` text for each message id that has streamed. -/
  streamed : List (Option String × String) := []

/-- Append a text delta for a message id, returning whether it was the first fragment. -/
private def StreamState.addDelta (state : StreamState) (messageId : Option String)
    (delta : String) : StreamState × Bool :=
  match state.streamed.find? (fun entry => entry.1 == messageId) with
  | some _ =>
      let updated := state.streamed.map fun entry =>
        if entry.1 == messageId then (entry.1, entry.2 ++ delta) else entry
      ({ streamed := updated }, false)
  | none =>
      ({ streamed := (messageId, delta) :: state.streamed }, true)

/-- Remove a message id's streamed text, returning what had accumulated for it. -/
private def StreamState.take (state : StreamState) (messageId : Option String) :
    Option String × StreamState :=
  match state.streamed.find? (fun entry => entry.1 == messageId) with
  | some entry =>
      let remaining := state.streamed.filter (fun other => other.1 != messageId)
      (some entry.2, { streamed := remaining })
  | none => (none, state)

/-- Render one session event to stdout and advance the per-question stream state. -/
private def reportEvent (conn : LeanIn.Runtime.Conn) (index : Nat)
    (stream : StreamState) (event : SessionEvent) :
    LeanIn.Task.EAsync IO.Error StreamState := do
  match event with
  | .messageDelta messageId (.textDelta _ delta _) =>
      let (next, first) := stream.addDelta messageId delta
      if first then
        let _ ← writeOn conn s!"A{index}: {delta}"
        pure next
      else
        let _ ← writeOn conn delta
        pure next
  | .messageDelivered messageId (.assistant message) =>
      let text := assistantText message
      let (streamedText, next) := stream.take messageId
      if text.isEmpty then
        pure next
      else
        match streamedText with
        | none =>
            let _ ← sayOn conn s!"A{index}: {text}"
            pure next
        | some streamed =>
            if streamed == text then
              let _ ← writeOn conn "\n"
              pure next
            else if !streamed.isEmpty then
              let _ ← writeOn conn "\n"
              let _ ← sayOn conn s!"A{index}: {text}"
              pure next
            else
              let _ ← writeOn conn s!"\nA{index}: {text}\n"
              pure next
  | .messageDelivered messageId _ =>
      pure (stream.take messageId).2
  | _ => pure stream

/-- Render a line's session events to stdout in order, threading stream state. -/
private def reportDelivered (conn : LeanIn.Runtime.Conn) (index : Nat)
    (stream : StreamState) (events : List SessionEvent) :
    LeanIn.Task.EAsync IO.Error StreamState := do
  match events with
  | [] => pure stream
  | event :: rest =>
      let next ← reportEvent conn index stream event
      reportDelivered conn index next rest

private def settledIn (events : List SessionEvent) : Bool :=
  events.any fun event =>
    match event with
    | .settled => true
    | _ => false

/-- Pump the session until the settlement event arrives, writing assistant answers through
the adopted stdout connection as they are delivered. A decode failure is recoverable and
intake continues. -/
async def settleLoop (ops : HookInterface)
    (push : LeanIn.Task.Item → BaseIO Unit) (outConn : LeanIn.Runtime.Conn)
    (index : Nat) (stream : StreamState) (state : SessionDriverState) :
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
      let sent : Except IO.Error StreamState :=
        await (LeanIn.Async.awaitOp push
          (reportDelivered outConn index stream events))
      match sent with
      | .error ioErr =>
          throw (.hookFailed s!"stdout delivery failed: {ioErr}")
      | .ok updated =>
          if settledIn events then
            return pumped.2
          else
            let state := pumped.2
            let stream := updated
            recurse

/-- Submit one question non-blockingly and pump until it settles. -/
async def ask (ops : HookInterface)
    (push : LeanIn.Task.Item → BaseIO Unit) (outConn : LeanIn.Runtime.Conn)
    (index : Nat) (question : String) (state : SessionDriverState) :
    SessionDriverState raises SessionError := do
  let next : SessionDriverState :=
    await (Session.send.run ops state
      (.prompt { message := question, images := none, streamingBehavior := none }))
  let settled : SessionDriverState :=
    await (settleLoop.run ops push outConn index { streamed := [] } next)
  return settled

/-- Read question lines from stdin until an empty line or end of input, asking each in
order and incrementing the answer index. A `> ` prompt precedes each read. A nonempty
end-of-input remainder is the final question. Returns the resulting state and the next
answer index. -/
async def questionLoop (ops : HookInterface)
    (push : LeanIn.Task.Item → BaseIO Unit)
    (reader : LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn)
    (outConn : LeanIn.Runtime.Conn)
    (state : SessionDriverState) (index : Nat) :
    (SessionDriverState × Nat) raises SessionError := do
  let prompted : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp push (writeOn outConn "> "))
  match prompted with
  | .error ioErr =>
      throw (.hookFailed s!"stdout prompt write failed: {ioErr}")
  | .ok () =>
      let readResult : Except IO.Error LeanIn.Net.RecvUntilResult :=
        await (LeanIn.Async.awaitOp push
          (LeanIn.Net.BufReader.readLine reader defaultMaxFrameBytes))
      match readResult with
      | .error ioErr => throw (.readFailed s!"stdin read failed: {ioErr}")
      | .ok .capped => throw (.readFailed "stdin line exceeded the read cap")
      | .ok (.found bytes) =>
          match String.fromUTF8? bytes with
          | none => throw (.readFailed "stdin line is not valid UTF-8")
          | some question =>
              if question.isEmpty then
                return (state, index)
              else
                let next : SessionDriverState :=
                  await (ask.run ops push outConn index question state)
                let state : SessionDriverState := next
                let index : Nat := index + 1
                recurse
      | .ok (.eof bytes) =>
          if bytes.isEmpty then
            return (state, index)
          else
            match String.fromUTF8? bytes with
            | none => throw (.readFailed "stdin remainder is not valid UTF-8")
            | some question =>
                if question.isEmpty then
                  return (state, index)
                else
                  let next : SessionDriverState :=
                    await (ask.run ops push outConn index question state)
                  return (next, index + 1)

/-- Safety net after the question loop: if a settlement stretch is still open, pump until
it closes before teardown. -/
async def settleGuard (ops : HookInterface)
    (push : LeanIn.Task.Item → BaseIO Unit) (outConn : LeanIn.Runtime.Conn)
    (index : Nat) (state : SessionDriverState) :
    SessionDriverState raises SessionError := do
  if state.stretchOpen then
    let settled : SessionDriverState :=
      await (settleLoop.run ops push outConn index { streamed := [] } state)
    return settled
  else
    return state

/-- Adopt this process's own stdin and stdout under the carrier loop, handshake one live
session, answer each question from stdin in order behind a `> ` prompt, guard any open
stretch, and tear the child down. -/
async def drive (ops : HookInterface) (push : LeanIn.Task.Item → BaseIO Unit) :
    UInt32 raises SessionError := do
  let connResult : Except IO.Error LeanIn.Runtime.Conn :=
    await (LeanIn.Async.awaitOp push LeanIn.Runtime.selfStdin)
  match connResult with
  | .error ioErr =>
      throw (.readFailed s!"stdin adoption failed: {ioErr}")
  | .ok conn =>
      let stdinConn : LeanIn.Runtime.Conn := conn
      let readerAct : LeanIn.Task.EAsync IO.Error
          (LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn) :=
        ioAct ((LeanIn.Net.BufReader.create LeanIn.Net.Pipe.connectedStream
          stdinConn).toIO)
      let readerResult : Except IO.Error
          (LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn) :=
        await (LeanIn.Async.awaitOp push readerAct)
      match readerResult with
      | .error ioErr =>
          throw (.readFailed s!"stdin reader creation failed: {ioErr}")
      | .ok reader =>
          let readerTyped : LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn := reader
          let outResult : Except IO.Error LeanIn.Runtime.Conn :=
            await (LeanIn.Async.awaitOp push LeanIn.Runtime.selfStdout)
          match outResult with
          | .error ioErr =>
              throw (.readFailed s!"stdout adoption failed: {ioErr}")
          | .ok outConn =>
              let outTyped : LeanIn.Runtime.Conn := outConn
              let state0 : SessionDriverState := await (Session.handshake.run ops)
              let outcome : SessionDriverState × Nat :=
                await (questionLoop.run ops push readerTyped outTyped state0 1)
              let settled : SessionDriverState :=
                await (settleGuard.run ops push outTyped (outcome.2 - 1) outcome.1)
              let _torn : SessionDriverState :=
                await (Session.teardown.run ops 10000 settled)
              return 0

/-- Lift one `HookInterface` callback into the `IO.Error`-failing-as-value task layer. -/
private def hookEAsync {α : Type}
    (register : (α → IO Unit) → (IO.Error → IO Unit) → IO Unit) :
    LeanIn.Task.EAsync IO.Error α :=
  ⟨fun k ctx => register
    (fun v => k (.ok v) ctx)
    (fun e => k (.error e) ctx)⟩

/-- Build the hooks over spawn options carrying the optional model argument, run the drive
machine under a carrier loop on a single-worker executor, and exit 0 on success or nonzero
with a diagnostic on any typed failure or outer `IO.Error`. -/
def main (args : List String) : IO UInt32 := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push ({ model := args.head? } : SpawnOptions)
  let prog : LeanIn.Task.EAsync IO.Error UInt32 := do
    let result ← captureError (drive hooks push)
    match result with
    | .ok code => pure code
    | .error err =>
        let _ ← ioAct (IO.eprintln s!"error: {repr err}")
        match ← captureError (hookEAsync hooks.terminateFn) with
        | .ok () => pure 1
        | .error reapErr => throw reapErr
  match ← LeanIn.Runtime.withCarrierLoop fun lp =>
      LeanIn.Runtime.runOn lp executor prog with
  | .ok code => pure code
  | .error ioErr =>
      IO.eprintln s!"error: {ioErr}"
      pure 1
