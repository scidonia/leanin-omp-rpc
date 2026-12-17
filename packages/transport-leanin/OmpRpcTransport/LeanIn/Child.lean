import OmpRpc.Spawn
import OmpRpc.Session
import OmpRpc.Wire
import OmpRpcTransport.LeanIn.Env
import LeanIn.Net.BufReader
import LeanIn.Net.Process
import LeanIn.Net.Pipe
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Time
import LeanIn.Sched.Executor
import LeanIn.Task.Select
import LeanIn.Task.Sync

/-!
# LeanIn child transport

The concrete `HookInterface` over a child process launched through `LeanIn.Net.Process.withSpawn`,
and the top-level runner that drives the `OmpRpc.Session` handshake, send, pump, and teardown
machines over those callbacks inside one LeanIn program.

## Public names

- `makeHooks (push : LeanIn.Task.Item → BaseIO Unit) (plan : SpawnPlan) :
  IO HookInterface` — builds the hook callback record for one session. The spawn hook
  launches the child described by `plan`: `.omp` renders its `SpawnOptions` through
  `OmpRpc.Spawn.render`, and `.custom` passes its argv and environment delta verbatim. Each
  callback schedules its existing `EAsync IO.Error` hook action through `push` and delivers
  the action's value to
  the machine's value continuation (`.ok x`, or the `Except String ...` result for the
  Except-carrying hooks) and an outer `IO.Error` to its failure continuation. The callbacks own
  a mutable child handle, stdout line reader, and the live clock; they are called sequentially
  by the session machines (or directly by a check such as the live handshake).
- `SessionRunConfig` — transport-local configuration for one runner invocation: the spawn
  plan (`spawn : SpawnPlan`, defaulting to `.omp` with all-default `SpawnOptions`), the
  single prompt, and the shutdown deadline budget in milliseconds.
- `runSession (config : SessionRunConfig) :
  IO (Except SessionError SessionDriverState)` — the top-level entry: builds the hooks
  from `config.spawn`,
  creates the LeanIn executor (`LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1`), and runs
  the session program to completion with `LeanIn.Runtime.run`. The program walks
  `Session.handshake`, sends the configured prompt through `Session.send`, pumps lines until
  the prompt's settlement stretch closes, and tears down with `Session.teardown` under
  `config.shutdownDeadlineMs`. Typed results (the final `SessionDriverState` or a
  `SessionError`) and hook detail strings travel as values; an exceptional `IO.Error` on the
  program's outer channel terminates the child through `terminate` inside the same program
  before the loop releases, surfaces the reap failure if reaping fails, and otherwise
  rethrows the original error.

## Child open

The spawn hook resolves the spawn plan: `.omp options` renders with `OmpRpc.Spawn.render`
(so the plan's `argv` and environment delta come from the renderer), while `.custom argv env`
supplies that argv and delta directly with no interpretation. The resolved argv must be
nonempty; an empty argv is refused with a detail string. The hook assembles the complete
child environment from the delta with `OmpRpcTransport.LeanIn.Env.childEnv` (a typed refusal
if the parent environment is unreadable or malformed), and calls `LeanIn.Net.Process.withSpawn` with
`argv[0]` as the executable, `argv[1..]` as the arguments, the inherited working directory
(the empty string), and the merged environment as `env := some ...`. The bracket runs as a
concurrent task: its body stores the delivered `Process` in the hook state, releases the
delivery semaphore, and parks on the finish semaphore; the spawn hook stores the bracket task
handle and races delivery against the bracket's settlement with `LeanIn.Task.select!`. A
delivery win means the child is launched and usable. A settlement win in that race window can
only be a launch failure (the body completes only after `terminate` releases the finish
semaphore): the failure becomes the detail string `SessionError.spawnFailed` carries through
`processSpawnErrorDetail`, and the delivery semaphore is released once so the parked losing
delivery branch completes. A render refusal, an environment refusal, and a LeanIn
`SpawnError` each become a detail string carried by `SessionError.spawnFailed`; the child is
never started with a partial environment.

No fd slots are passed to `withSpawn`, so the delivered stdin, stdout, and stderr ends are
always `some` (managed pipes); `none` in `LeanIn.Net.Process`'s accessors denotes a
caller-owned inherited descriptor, which this transport never produces. The hooks nevertheless
handle `none` totally: `write` and `readLine` refuse with a typed detail string naming the
missing managed end, and `closeStdin` is a silent no-op.

## Independent read and write paths

"Independent read and write loops" means the two directions are separate paths over the
child's connections, not concurrent fibers: the `OmpRpc.Session` primitives drive the hooks
sequentially (handshake read, send write, pump read and reply write, next read, then
teardown's armed drain reads), so no concurrent per-direction loop is needed or observable.
The read path is a `LeanIn.Net.BufReader` over the child's stdout, created when spawn delivery
hands over the process and delivering one `\n`-delimited line per `BufReader.readLine` call
under the mandatory cap `readLineCap` (1 MiB, mirroring the wire protocol's default maximum
frame size, `defaultMaxFrameBytes`); the reader owns suffix retention, so no separate line
buffer or pending list is kept. A line that reaches the cap without a newline is refused as a
typed read failure rather than retried. The write path is a partial-accept advance-and-retry
loop over `ConnectedStream.write` on the child's stdin (the `writeAll` pattern). Neither path
couples to the other's buffering. The write hook hands one full encoded frame's bytes,
including its trailing newline, to the stream verbatim.

## Armed drain reads

An unarmed `readLine none` runs one `BufReader.readLine` call over stdout under
`readLineCap`: a found line is delivered without its trailing newline, a line that reaches the
cap without a newline is a read-failure detail, and at end of stream a nonempty remainder is
delivered as one final line with `eofReached` recorded, before the next read reports `eof`
(the lenient policy). An armed `readLine (some budget)` wraps the **whole** single read — the
`BufReader.readLine` call under `readLineCap` — in one `LeanIn.Runtime.withTimeout` on the
live clock with that budget, so the deadline covers the entire read rather than restarting
per refill. The race outcomes map as `none` → `SessionRead.timedOut`, and a completed result
→ that result (`line`, `eof`, or a read failure detail). An error during the read is returned
as the detail string carried by `SessionError.readFailed`. `Session.teardown` is the only
caller that arms its drain reads, using `SessionRunConfig.shutdownDeadlineMs`; a `timedOut`
there surfaces as `SessionError.shutdownDeadlineExpired`.

## Close and termination

`closeStdin` closes the child's stdin connection through `ConnectedStream.close`, which
delivers EOF to the child (a `none` stdin end is a no-op). The child's lifecycle is owned by
the `LeanIn.Net.Process.withSpawn` bracket: on every exit path of its body — a normal return
after the finish signal, a body channel error, and task cancellation — the bracket kills the
child with signal 9 and awaits its reap before it settles, tolerating the already-terminated
ESRCH refusal beside a terminated child and delivering a launch failure as the typed
`SpawnError` value. `terminate` clears the child handle, releases the finish semaphore, awaits
the bracket's settlement, and surfaces a teardown failure on the `EAsync IO.Error` channel;
otherwise it returns silently (normal settlement, launch-failure settlement, and an
already-reaped child all keep the silent completion). Repeating `terminate` is a no-op: the
second release is an extra permit and awaiting a settled bracket handle is immediate. A
`terminate` before any spawn is a no-op. The P9-era caller-side reap routine — the kill →
wait → clear sequence and its typed surfacing rules — is subsumed by the bracket; what
remains caller-owned is render and environment assembly, the launch-failure race and its
detail mapping, the finish signal and settlement await, teardown-failure surfacing, and the
`Option Conn` invariant above.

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

/-- The value a spawn bracket settles with: its outer `IO.Error` channel around the typed
launch-failure result. -/
private abbrev BracketOutcome :=
  Except IO.Error (Except LeanIn.Net.Process.SpawnError Unit)

/-- The mutable state shared by one session's hooks: the child handle, the scoped-spawn
bracket task and its finish semaphore, the buffered stdout reader, and whether stdout reached
EOF. -/
private structure ChildState where
  /-- The spawned child, once the spawn hook succeeded. -/
  process : Option LeanIn.Net.Process.Process := none
  /-- The scoped-spawn bracket running the child, once the spawn hook started it. -/
  bracket : Option (LeanIn.Task.Task BracketOutcome) := none
  /-- Released by `terminate` so the bracket body returns and the bracket tears the child down. -/
  finish : Option LeanIn.Task.Sync.Semaphore := none
  /-- The buffered stdout reader, created when spawn delivery hands over the child. -/
  reader : Option (LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn) := none
  /-- Whether stdout reached EOF and its remainder has been handled. -/
  eofReached : Bool := false

/-- The maximum stdout line length in bytes, mirroring the wire protocol's default maximum
frame size (`defaultMaxFrameBytes`). A line that reaches the cap without a newline is refused
as a typed read failure rather than retried. -/
private def readLineCap : Nat := defaultMaxFrameBytes

/-- Resolve a spawn plan into the complete argument vector and environment delta: `.omp`
renders its options through `OmpRpc.Spawn.render` and maps a render refusal to the hook's
detail string, while `.custom` supplies its argv and delta verbatim. -/
private def resolvePlan (plan : SpawnPlan) :
    Except String (List String × List (String × String)) :=
  match plan with
  | .omp options =>
      match render options with
      | .error err => .error (renderErrorDetail err)
      | .ok rendered => .ok (rendered.argv, rendered.env)
  | .custom argv env => .ok (argv, env)

/-- The spawn hook: resolve the spawn plan, assemble the complete child environment, start the
scoped-spawn bracket as a concurrent task, and race child delivery against bracket
settlement. A launch failure maps to the hook's detail string and frees the parked delivery
branch. -/
private def openChild (plan : SpawnPlan) (state : IO.Ref ChildState) :
    LeanIn.Task.EAsync IO.Error (Except String Unit) := do
  match resolvePlan plan with
  | .error detail => pure (.error detail)
  | .ok (argv, envDelta) =>
      match argv with
      | [] => pure (.error "spawn plan produced an empty argv")
      | file :: args => do
          let envResult ← ioAct (childEnv envDelta)
          match envResult with
          | .error err => pure (.error (envErrorDetail err))
          | .ok env => do
              let delivery ← ioAct (LeanIn.Task.Sync.Semaphore.new 0)
              let finish ← ioAct (LeanIn.Task.Sync.Semaphore.new 0)
              let bracketTask ← LeanIn.Task.EAsync.ofAsync
                (LeanIn.Task.Async.spawn
                  (LeanIn.Net.Process.withSpawn file args.toArray "" (some env)
                    (body := fun process => do
                      let st ← ioAct state.get
                      let reader ←
                        match LeanIn.Net.Process.stdout process with
                        | some stdout =>
                            let created ← ioAct
                              ((LeanIn.Net.BufReader.create LeanIn.Net.Pipe.connectedStream
                                stdout).toIO)
                            pure (some created)
                        | none => pure none
                      ioAct (state.set
                        { st with process := some process, reader := reader })
                      let push ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.push
                      ioAct (delivery.release push)
                      LeanIn.Task.EAsync.ofAsync finish.acquire)))
              let st ← ioAct state.get
              ioAct (state.set { st with bracket := some bracketTask, finish := some finish })
              let push ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.push
              select!
              | _ ← delivery.acquire => pure (.ok ())
              | settled ← LeanIn.Task.Async.await bracketTask => do
                  let detail :=
                    match settled with
                    | .ok (.error err) => processSpawnErrorDetail err
                    | .ok (.ok ()) => "child spawn bracket settled before delivery"
                    | .error ioErr => s!"child spawn bracket failed before delivery: {ioErr}"
                  ioAct (delivery.release push)
                  pure (.error detail)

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

/-- Read one stdout line through the buffered reader under `readLineCap`: a found line is
delivered without its trailing newline, a capped line is a typed read failure without retry,
and a stream end delivers a nonempty remainder as one final line before later reads report
`eof`. A stream read error is a detail string. -/
private def readLineOnce (state : IO.Ref ChildState)
    (reader : LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn) :
    LeanIn.Task.EAsync IO.Error (Except String SessionRead) := do
  let st ← ioAct state.get
  if st.eofReached then
    pure (.ok .eof)
  else do
    let result ← captureError (LeanIn.Net.BufReader.readLine reader readLineCap)
    match result with
    | .error ioErr => pure (.error s!"stdout read failed: {ioErr}")
    | .ok .capped =>
        pure (.error s!"stdout line exceeded the read cap of {readLineCap} bytes")
    | .ok (.found bytes) => pure (.ok (.line bytes))
    | .ok (.eof bytes) =>
        ioAct (state.set { st with eofReached := true })
        if bytes.isEmpty then
          pure (.ok .eof)
        else
          pure (.ok (.line bytes))

/-- Race an `IO.Error`-channel computation against a live-clock deadline given in
milliseconds, returning `none` when the deadline wins and the computation's value otherwise.
An outer `IO.Error` from either arm propagates on the `IO.Error` channel. -/
private def withTimeoutExcept {α : Type} (clock : LeanIn.Runtime.Clock) (ms : Nat)
    (a : LeanIn.Task.EAsync IO.Error α) :
    LeanIn.Task.EAsync IO.Error (Option α) :=
  ⟨fun k ctx =>
    (LeanIn.Runtime.Time.withTimeout clock (Std.Time.Millisecond.Offset.ofNat ms) a).step
      (fun r ctx' =>
        match r with
        | some (.ok v) => k (.ok (some v)) ctx'
        | some (.error ioErr) => k (.error ioErr) ctx'
        | none => k (.ok none) ctx') ctx⟩

/-- Terminate the child through its scoped-spawn bracket: clear the child handle, release the
finish semaphore so the bracket body returns, and await the bracket settlement (which kills
and reaps the child before it settles). A teardown failure is surfaced on the outer
`IO.Error` channel; normal, launch-failure, and already-reaped settlements stay silent. A
missing bracket is a no-op, and a repeated terminate is a no-op. -/
private def terminateChild (state : IO.Ref ChildState) : LeanIn.Task.EAsync IO.Error Unit := do
  let st ← ioAct state.get
  match st.bracket with
  | none => pure ()
  | some bracketTask => do
      ioAct (state.set { st with process := none })
      let push ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.push
      match st.finish with
      | some finish => ioAct (finish.release push)
      | none => pure ()
      let settled ← LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.await bracketTask)
      match settled with
      | .ok (.ok ()) => pure ()
      | .ok (.error _) => pure ()
      | .error ioErr => throw ioErr

/-- Schedule one existing `EAsync IO.Error` hook action through the executor's inject and
deliver its value to `resume` (or its outer `IO.Error` to `fail`). -/
private def runHookAction {α : Type} (push : LeanIn.Task.Item → BaseIO Unit)
    (action : LeanIn.Task.EAsync IO.Error α)
    (resume : α → IO Unit) (fail : IO.Error → IO Unit) : IO Unit :=
  LeanIn.Async.awaitOp push action (fun result =>
    match result with
    | .ok value => resume value
    | .error ioErr => fail ioErr)

/-- Build the `HookInterface` over a child launched from `plan`. Each hook callback schedules
its existing `EAsync` action through `push` and delivers the action's value or outer
`IO.Error`; the callbacks own the mutable child state and are meant to be driven by one
session program on a LeanIn executor. -/
def makeHooks (push : LeanIn.Task.Item → BaseIO Unit) (plan : SpawnPlan) :
    IO HookInterface := do
  let runtimeHooks ← LeanIn.Runtime.Hooks.new
  let clock := LeanIn.Runtime.Clock.live runtimeHooks
  let state ← IO.mkRef ({} : ChildState)
  let stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn :=
    LeanIn.Net.Pipe.connectedStream
  pure
    { spawnFn := fun resume fail =>
        runHookAction push (openChild plan state) resume fail
    , writeFn := fun bytes resume fail =>
        runHookAction push (do
          let st ← ioAct state.get
          match st.process with
          | none => pure (.error "child is not spawned")
          | some process =>
              match LeanIn.Net.Process.stdin process with
              | some conn => writeAll stream conn bytes 0 1024
              | none =>
                  pure (.error
                    "child stdin is not available (inherited descriptor without a managed pipe end)"))
          resume fail
    , readLineFn := fun budget resume fail =>
        runHookAction push (do
          let st ← ioAct state.get
          match st.process with
          | none => pure (.error "child is not spawned")
          | some process =>
              match LeanIn.Net.Process.stdout process with
              | none =>
                  pure (.error
                    "child stdout is not available (inherited descriptor without a managed pipe end)")
              | some _ =>
                  match st.reader with
                  | none => pure (.error "child stdout reader is not available")
                  | some reader =>
                      match budget with
                      | none => readLineOnce state reader
                      | some ms =>
                          match ← withTimeoutExcept clock ms (readLineOnce state reader) with
                          | none => pure (.ok .timedOut)
                          | some result => pure result)
          resume fail
    , closeStdinFn := fun resume fail =>
        runHookAction push (do
          let st ← ioAct state.get
          match st.process with
          | none => pure ()
          | some process =>
              match LeanIn.Net.Process.stdin process with
              | some conn => stream.close conn
              | none => pure ())
          resume fail
    , terminateFn := fun resume fail =>
        runHookAction push (terminateChild state) resume fail
    }

/-- Configuration for one transport runner invocation: the spawn plan that launches the
child (the default is `.omp` with all-default `SpawnOptions`), the single prompt submitted
through `Session.send`, and the deadline budget in milliseconds handed to each armed drain
read of `Session.teardown`. -/
structure SessionRunConfig where
  /-- How the child process is spawned. -/
  spawn : SpawnPlan := default
  /-- Parameters of the single `prompt` command the runner submits. -/
  prompt : PromptParams
  /-- Deadline budget in milliseconds handed to each teardown drain read. -/
  shutdownDeadlineMs : Nat
  deriving BEq, Inhabited

/-- Pump lines until the submitted prompt's settlement stretch closes: EOF before settlement
raises `SessionError.readFailed`, a recoverable decode failure is already recorded by the
driver and intake continues, and a stepped line leaves the loop to the next pump until the
stretch closes. -/
async def pumpUntilSettled (ops : HookInterface) (state : SessionDriverState) :
    SessionDriverState raises SessionError := do
  if !state.stretchOpen then
    return state
  else
    let pumped : SessionPump × SessionDriverState :=
      await (Session.pump.run ops state)
    match pumped.1 with
    | .eof => throw (.readFailed "end of stream before settlement")
    | .parseError _ =>
        let state := pumped.2
        recurse
    | .line _ _ =>
        let state := pumped.2
        recurse

/-- Walk one session lifecycle over the injected hooks: the ready/negotiate handshake, the
configured prompt submission, intake until the prompt's settlement stretch closes, and
teardown under `config.shutdownDeadlineMs`. -/
async def driveSession (ops : HookInterface) (config : SessionRunConfig) :
    SessionDriverState raises SessionError := do
  let state : SessionDriverState := await (Session.handshake.run ops)
  let submitted : SessionDriverState :=
    await (Session.send.run ops state (.prompt config.prompt))
  let settled : SessionDriverState :=
    await (pumpUntilSettled.run ops submitted)
  let torn : SessionDriverState :=
    await (Session.teardown.run ops config.shutdownDeadlineMs settled)
  return torn

/-- Lift one `HookInterface` callback into the `IO.Error`-failing-as-value task layer. -/
private def hookEAsync {α : Type}
    (register : (α → IO Unit) → (IO.Error → IO Unit) → IO Unit) :
    LeanIn.Task.EAsync IO.Error α :=
  ⟨fun k ctx => register
    (fun v => k (.ok v) ctx)
    (fun e => k (.error e) ctx)⟩

/-- Run one prompt session against a child spawned from `config.spawn`: build the hooks,
create the single-worker LeanIn executor, and drive the session lifecycle to completion with
`LeanIn.Runtime.run`. The program's typed result is returned as
`Except SessionError SessionDriverState`: the drive machine's typed raises deliver through
that value (a raw hook `IO.Error` maps into `SessionError.hookFailed` exactly once via
`IntoRaise`), and the child is reaped with `terminate` on every program exit through the
`finally` finalizer before the loop releases. The program's outer `IO.Error` channel now
carries only a reap failure from the finalizer; that failure is surfaced instead of the
result and rethrown at the `IO` boundary. -/
def runSession (config : SessionRunConfig) :
    IO (Except SessionError SessionDriverState) := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push config.spawn
  let sessionProg : LeanIn.Task.EAsync IO.Error (Except SessionError SessionDriverState) := do
    let result ← captureError (driveSession hooks config)
    pure result
  let terminateFinalizer : LeanIn.Task.Async Unit :=
    ⟨fun k ctx => (hookEAsync hooks.terminateFn).step (fun r ctx' =>
      match r with
      | .ok () => k () ctx'
      | .error ioErr => throw ioErr) ctx⟩
  let prog : LeanIn.Task.EAsync IO.Error (Except SessionError SessionDriverState) :=
    LeanIn.Task.Async.«finally» sessionProg terminateFinalizer
  match ← LeanIn.Runtime.run executor prog with
  | .ok result => pure result
  | .error ioErr => throw ioErr
