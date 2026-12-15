import OmpRpc.Spawn
import OmpRpc.Session
import OmpRpcTransport.LeanIn.Env
import OmpRpcTransport.LeanIn.LineBuffer
import LeanIn.Net.Process
import LeanIn.Net.Pipe
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Time
import LeanIn.Sched.Executor

/-!
# LeanIn child transport

The concrete `SessionHooks` over a child process launched through `LeanIn.Net.Process.spawn`,
and the top-level runner that drives `OmpRpc.Session.run` over those hooks inside one LeanIn
program.

## Public names

- `makeHooks (options : SpawnOptions) :
  IO (SessionHooks (LeanIn.Task.EAsync IO.Error))` — builds the hook record for one session.
  The hooks own a mutable child handle, line buffer, and the live clock; they are called
  sequentially by the session driver (or directly by a check such as the live handshake).
- `runSession (options : SpawnOptions) (config : SessionConfig) :
  IO (Except SessionError SessionSummary)` — the top-level entry: builds the hooks, creates
  the LeanIn executor (`LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1`), and runs the
  `Session.run` program to completion with `LeanIn.Runtime.run`. Typed `SessionError` results
  and hook detail strings travel as values; an exceptional `IO.Error` on the program's outer
  channel reaps the child with `terminate` inside the same program before the loop releases,
  surfaces the reap failure if reaping fails, and otherwise rethrows the original error.

## Child open

The spawn hook renders `SpawnOptions` with `OmpRpc.Spawn.render`, assembles the complete child
environment with `OmpRpcTransport.LeanIn.Env.childEnv` (a typed refusal if the parent
environment is unreadable or malformed), and calls `LeanIn.Net.Process.spawn` with
`argv[0]` as the executable, `argv[1..]` as the arguments, the inherited working directory
(the empty string), and the merged environment as `env := some ...`. A render refusal, an
environment refusal, and a LeanIn `SpawnError` each become the detail string carried by
`SessionError.spawnFailed`; the child is never started with a partial environment.

## Independent read and write paths

"Independent read and write loops" means the two directions are separate paths over the
child's connections, not concurrent fibers: `OmpRpc.Session.run` drives the hooks
sequentially (intake read, reply write, next read), so no concurrent per-direction loop is
needed or observable. The read path is a chunk-read → `LineBuffer.feed` assembly loop over
the child's stdout; the write path is a partial-accept advance-and-retry loop over
`ConnectedStream.write` on the child's stdin (the `writeAll` pattern). Neither path couples
to the other's buffering. The write hook hands one full encoded frame's bytes, including its
trailing newline, to the stream verbatim.

## Armed drain reads

An unarmed `readLine none` runs the bare line-assembly loop over stdout; a `none` chunk read
is EOF, and at EOF `LineBuffer.drain` surfaces a nonempty remainder as one final line before
the next read reports `eof` (the lenient policy). An armed `readLine (some budget)` wraps the
**whole** line-assembly computation — every chunk read until one line is assembled, the EOF
drain included — in one `LeanIn.Runtime.withTimeout` on the live clock with that budget, so
the deadline covers the entire read rather than restarting per chunk. The race outcomes map
as `none` → `SessionRead.timedOut`, and a completed result → that result (`line`, `eof`, or
a read failure detail). An error during line assembly is returned as the detail string
carried by `SessionError.readFailed`.

## Close and termination

`closeStdin` closes the child's stdin connection through `ConnectedStream.close`, which
delivers EOF to the child. `terminate` is the reap routine: it sends SIGKILL through
`Process.kill`, awaits termination through `Process.wait`, and then clears the child handle,
in that order, so the handle is cleared during every reap attempt and a repeated terminate is
a no-op. Failures surface on the `EAsync IO.Error` channel: a `wait` failure is thrown as a
typed error (termination unconfirmed); a `kill` failure is surfaced only when the `wait` did
not resolve, with the kill detail carried beside the wait failure; a kill refusal beside a
resolved wait (the already-reaped ESRCH) is not surfaced, since termination is confirmed.
`runSession` runs `terminate` when the session program fails on its outer `IO.Error` channel,
before the LeanIn loop releases, surfacing the reap failure if reaping fails and otherwise
rethrowing the original error.
-/

/-- Lift a plain `IO` action into the `IO.Error` failing-as-value monad. -/
private def ioAct {α : Type} (act : IO α) : LeanIn.Task.EAsync IO.Error α :=
  LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO act)

/-- Capture an async computation's typed failure as a value, keeping only `IO.Error` in the
outer channel. -/
private def captureError {ε α : Type} (a : LeanIn.Task.EAsync ε α) :
    LeanIn.Task.EAsync IO.Error (Except ε α) :=
  ⟨fun k ctx => a.step (fun r ctx' => k (.ok r) ctx') ctx⟩

/-- Map a spawn-render refusal to the detail string `SessionError.spawnFailed` carries. -/
private def renderErrorDetail : SpawnError → String
  | .atFileArgument arg => s!"spawn render refused: argument '{arg}' starts with @"
  | .rejectedFlag flag => s!"spawn render refused: flag '{flag}' is rejected in RPC mode"
  | .bareResume => "spawn render refused: bare --resume"
  | .duplicateFlag flag => s!"spawn render refused: duplicate flag '{flag}'"
  | .forkWithNoSession => "spawn render refused: --fork with --no-session"
  | .invalidSessionId value => s!"spawn render refused: invalid session id '{value}'"
  | .invalidProfile value => s!"spawn render refused: invalid profile '{value}'"

/-- Map a child-environment refusal to the detail string `SessionError.spawnFailed` carries. -/
private def envErrorDetail : EnvError → String
  | .unreadable detail => s!"child environment unreadable: {detail}"
  | .malformedEntry entry => s!"malformed parent environment entry: {entry}"

/-- Map a LeanIn spawn refusal or failure to the detail string `SessionError.spawnFailed`
carries. -/
private def processSpawnErrorDetail : LeanIn.Net.Process.SpawnError → String
  | .spawnFailed status name => s!"child spawn failed: libuv status {status} for '{name}'"
  | .refused message => s!"child spawn refused: {message}"

/-- The mutable state shared by one session's hooks: the child handle, the line buffer, lines
already assembled but not yet returned, and whether stdout reached EOF. -/
private structure ChildState where
  /-- The spawned child, once the spawn hook succeeded. -/
  process : Option LeanIn.Net.Process.Process := none
  /-- Retained bytes after the last complete `\n`-terminated line. -/
  buffer : LineBuffer := LineBuffer.empty
  /-- Complete lines assembled but not yet delivered by `readLine`. -/
  pending : List ByteArray := []
  /-- Whether stdout reached EOF and its remainder has been handled. -/
  eofReached : Bool := false

/-- The read size of one stdout chunk. -/
private def readChunkSize : UInt64 := 4096

/-- The spawn hook: render the options, assemble the complete child environment, and launch
the child through LeanIn's subprocess API. Failures become the hook's detail string. -/
private def openChild (options : SpawnOptions) (state : IO.Ref ChildState) :
    LeanIn.Task.EAsync IO.Error (Except String Unit) := do
  match render options with
  | .error err => pure (.error (renderErrorDetail err))
  | .ok rendered =>
      match rendered.argv with
      | [] => pure (.error "spawn render produced an empty argv")
      | file :: args => do
          let envResult ← ioAct (childEnv rendered)
          match envResult with
          | .error err => pure (.error (envErrorDetail err))
          | .ok env => do
              let spawned ← captureError
                (LeanIn.Net.Process.spawn file args.toArray "" (some env))
              match spawned with
              | .ok process => do
                  let st ← ioAct state.get
                  ioAct (state.set { st with process := some process })
                  pure (.ok ())
              | .error err => pure (.error (processSpawnErrorDetail err))

/-- Write the whole buffer to `conn` through the connected-stream adapter, advancing by the
count each completed write accepted. A zero accept, an over-reported accept, exhausting the
fuel bound, or a terminal write error becomes the hook's detail string. -/
private partial def writeAll (stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn)
    (conn : LeanIn.Runtime.Conn) (bytes : ByteArray) (off : Nat) :
    Nat → LeanIn.Task.EAsync IO.Error (Except String Unit)
  | 0 =>
      pure (.error
        s!"write did not complete after {off} of {bytes.size} bytes")
  | fuel + 1 =>
      if off >= bytes.size then
        pure (.ok ())
      else do
        let chunk := bytes.extract off bytes.size
        let accepted ← captureError (stream.write conn chunk)
        match accepted with
        | .error ioErr => pure (.error s!"write failed at offset {off}: {ioErr}")
        | .ok accepted =>
            if accepted == 0 then
              pure (.error s!"write accepted zero bytes at offset {off}")
            else if accepted > bytes.size - off then
              pure (.error
                s!"write reported {accepted} accepted bytes for remaining {bytes.size - off}")
            else
              writeAll stream conn bytes (off + accepted) fuel

/-- Assemble one JSONL line from stdout chunk reads over `LineBuffer`: return already
assembled pending lines first, read chunks until a line completes, and on EOF surface the
`LineBuffer.drain` remainder as one final line before reporting `eof`. An empty chunk before
EOF or a stream read error is a detail string. -/
private partial def assembleLine (state : IO.Ref ChildState)
    (stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn)
    (stdout : LeanIn.Runtime.Conn) :
    LeanIn.Task.EAsync IO.Error (Except String SessionRead) := do
  let st ← ioAct state.get
  match st.pending with
  | line :: rest =>
      ioAct (state.set { st with pending := rest })
      pure (.ok (.line line))
  | [] =>
      if st.eofReached then
        pure (.ok .eof)
      else do
        let chunkResult ← captureError (stream.read stdout readChunkSize)
        match chunkResult with
        | .error ioErr => pure (.error s!"stdout read failed: {ioErr}")
        | .ok none =>
            match drain st.buffer with
            | line :: rest =>
                ioAct (state.set
                  { st with buffer := LineBuffer.empty, pending := rest, eofReached := true })
                pure (.ok (.line line))
            | [] =>
                ioAct (state.set
                  { st with buffer := LineBuffer.empty, eofReached := true })
                pure (.ok .eof)
        | .ok (some chunk) =>
            if chunk.isEmpty then
              pure (.error "stdout read returned an empty chunk before end of stream")
            else
              let (buffer, lines) := feed st.buffer chunk
              match lines with
              | [] =>
                  ioAct (state.set { st with buffer := buffer })
                  assembleLine state stream stdout
              | line :: rest =>
                  ioAct (state.set { st with buffer := buffer, pending := rest })
                  pure (.ok (.line line))

/-- Race an `IO.Error`-channel computation against a live-clock deadline given in
milliseconds, returning `none` when the deadline wins and the computation's value otherwise.
An outer `IO.Error` from either arm propagates on the `IO.Error` channel. -/
private def withTimeoutExcept {α : Type} (clock : LeanIn.Runtime.Clock) (ms : Nat)
    (a : LeanIn.Task.EAsync IO.Error α) :
    LeanIn.Task.EAsync IO.Error (Option α) :=
  ⟨fun k ctx =>
    (LeanIn.Runtime.withTimeout clock (Std.Time.Millisecond.Offset.ofNat ms) a).step
      (fun r ctx' =>
        match r with
        | some (.ok v) => k (.ok (some v)) ctx'
        | some (.error ioErr) => k (.error ioErr) ctx'
        | none => k (.ok none) ctx') ctx⟩

/-- Reap the child once: send SIGKILL, await termination, then clear the child handle. A
missing child handle is a no-op. A wait failure is surfaced as a typed error; a kill failure
is surfaced only beside a wait failure, carrying its detail beside the wait detail; a kill
refusal beside a resolved wait is not surfaced. -/
private def reapChild (state : IO.Ref ChildState) : LeanIn.Task.EAsync IO.Error Unit := do
  let st ← ioAct state.get
  match st.process with
  | none => pure ()
  | some process => do
      let killResult ← captureError (LeanIn.Net.Process.kill process)
      let waitResult ← captureError (LeanIn.Net.Process.wait process)
      ioAct (state.set { st with process := none })
      match waitResult with
      | .ok _ => pure ()
      | .error waitErr =>
          match killResult with
          | .ok _ => throw waitErr
          | .error killErr =>
              throw (IO.userError
                s!"child reap failed: kill failed: {killErr}; wait failed: {waitErr}")

/-- Build the `SessionHooks` over a child launched from `options`. Each hook call acts on the
child state owned by this hook record; the record is meant to be driven by one session
program on a LeanIn executor. -/
def makeHooks (options : SpawnOptions) :
    IO (SessionHooks (LeanIn.Task.EAsync IO.Error)) := do
  let runtimeHooks ← LeanIn.Runtime.Hooks.new
  let clock := LeanIn.Runtime.Clock.live runtimeHooks
  let state ← IO.mkRef ({} : ChildState)
  let stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn :=
    LeanIn.Net.Pipe.connectedStream
  pure
    { spawn := openChild options state
    , write := fun bytes => do
        let st ← ioAct state.get
        match st.process with
        | none => pure (.error "child is not spawned")
        | some process =>
            match LeanIn.Net.Process.stdin process with
            | some conn => writeAll stream conn bytes 0 1024
            | none =>
                pure (.error
                  "child stdin is not available (inherited descriptor without a managed pipe end)")
    , readLine := fun budget => do
        let st ← ioAct state.get
        match st.process with
        | none => pure (.error "child is not spawned")
        | some process =>
            match LeanIn.Net.Process.stdout process with
            | some stdout =>
                let assembly := assembleLine state stream stdout
                match budget with
                | none => assembly
                | some ms =>
                    match ← withTimeoutExcept clock ms assembly with
                    | none => pure (.ok .timedOut)
                    | some result => pure result
            | none =>
                pure (.error
                  "child stdout is not available (inherited descriptor without a managed pipe end)")
    , closeStdin := do
        let st ← ioAct state.get
        match st.process with
        | none => pure ()
        | some process =>
            match LeanIn.Net.Process.stdin process with
            | some conn => stream.close conn
            | none => pure ()
    , terminate := reapChild state
    }

/-- Run one prompt session against a child spawned from `options`: build the hooks, create
the single-worker LeanIn executor, and drive `Session.run` to completion with
`LeanIn.Runtime.run`. The program's typed result is returned as
`Except SessionError SessionSummary`. If the session program fails on its outer `IO.Error`
channel, the child is reaped with `terminate` inside the same program before the loop
releases; a reap failure is surfaced instead, and otherwise the original `IO.Error` is
rethrown at the `IO` boundary. -/
def runSession (options : SpawnOptions) (config : SessionConfig) :
    IO (Except SessionError SessionSummary) := do
  let hooks ← makeHooks options
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let prog : LeanIn.Task.EAsync IO.Error (Except SessionError SessionSummary) := do
    match ← captureError (Session.run hooks config) with
    | .ok result => pure result
    | .error ioErr =>
        match ← captureError hooks.terminate with
        | .ok () => throw ioErr
        | .error reapErr => throw reapErr
  match ← LeanIn.Runtime.run executor prog with
  | .ok result => pure result
  | .error ioErr => throw ioErr
