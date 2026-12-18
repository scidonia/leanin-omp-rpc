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
import LeanIn.Task.Sync

/-!
# LeanIn child transport

The concrete `HookInterface` over a child process launched through `LeanIn.Net.Process.withSpawn`,
and the top-level runner that drives the `OmpRpc.Session` handshake, send, pump, and teardown
machines over those machine-typed hook entries inside one LeanIn program.

## Public names

- `makeHooks (push : LeanIn.Task.Item → BaseIO Unit) (plan : SpawnPlan) :
  IO HookInterface` — builds the hook entry record for one session. The `push` field carries
  the executor route the guarded `Task.Async` awaitable uses to start each entry. Each hook
  is a compiled `async def` entry (`openChild`, `hookWrite`, `hookReadLine`, `hookCloseStdin`,
  `terminateChild`) that drives its action through `push` and returns its typed result
  (`.ok x`, or the `Except String ...` result for the Except-carrying hooks) or a raw
  `IO.Error` on its failure channel. The spawn entry launches the child described by `plan`:
  `.omp` renders its `SpawnOptions` through `OmpRpc.Spawn.render`, and `.custom` passes its
  argv and environment delta verbatim. The entries own a mutable child handle, stdout line
  reader, and the live clock; they are driven sequentially by the session machines (or
  directly by a check such as the live handshake).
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
  `SessionError`) and hook detail strings travel as values. The session program is a compiled
  `async def` machine whose first top-level item is a `finally do` terminate finalizer, so on
  every exit path the child is reaped through `terminate` inside the same program before the
  loop releases; a reap failure surfaces as the finalizer's typed `IO.Error` failure, wins
  over the body result, and is rethrown at the `IO` boundary, while a successful termination
  preserves the body result.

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
handle and races delivery against the bracket's settlement in a compiled `async def` machine.
The race uses leanin's first-wins `RawCell` wrapper pair: the `waitDelivery` and `waitBracket`
wrapper machines each await one side (`Semaphore.acquire delivery` and
`LeanIn.Task.Async.await bracketTask`) and funnel its result into one common `DeliveryRace`
type (`.delivered` or `.settled`), racing one shared `LeanIn.Runtime.RawCell` created with an
ascribed `RawCell.new` binding and joined with an ascribed `RawCell.await` binding. A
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
typed read failure rather than retried. The write path is a compiled `writeAll` state machine
over `ConnectedStream.write` on the child's stdin: it completes when the remaining buffer is
empty, and each step writes the unconsumed suffix, advances by the accepted count, decrements
its fuel bound, and re-enters; a zero accept, an over-reported accept, exhausted fuel, or a
write error becomes the hook's detail string. Neither path couples to the other's buffering.
The write hook hands one full encoded frame's bytes, including its trailing newline, to the
stream verbatim.

## Armed drain reads

An unarmed `readLine none` runs one `BufReader.readLine` call over stdout under
`readLineCap`: a found line is delivered without its trailing newline, a line that reaches the
cap without a newline is a read-failure detail, and at end of stream a nonempty remainder is
delivered as one final line with `eofReached` recorded, before the next read reports `eof`
(the lenient policy). An armed `readLine (some budget)` wraps the **whole** single read — the
`readLineOnce` machine's `BufReader.readLine` call under `readLineCap` — in one
`LeanIn.Runtime.timeoutRaw` race on the live clock with that budget, so the deadline covers
the entire read rather than restarting per refill. The race outcomes map as `none` →
`SessionRead.timedOut`, a completed result → that result (`line`, `eof`, or a read failure
detail), and a machine raise propagates on the hook's `IO.Error` failure channel (unchanged
from base), while a read failure during the read is the detail string carried by
`SessionError.readFailed`. `Session.teardown` is the only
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
the bracket's settlement, and surfaces a teardown failure on the entry's `IO.Error` failure
channel; otherwise it returns silently (normal settlement, launch-failure settlement, and an
already-reaped child all keep the silent completion). Repeating `terminate` is a no-op: the
second release is an extra permit and awaiting a settled bracket handle is immediate. A
`terminate` before any spawn is a no-op. The P9-era caller-side reap routine — the kill →
wait → clear sequence and its typed surfacing rules — is subsumed by the bracket; what
remains caller-owned is render and environment assembly, the launch-failure race and its
detail mapping, the finish signal and settlement await, teardown-failure surfacing, and the
`Option Conn` invariant above.

`runSession` declares `terminate` as the session program's top-level `finally do` finalizer,
so `terminate` runs on every exit path of the compiled async machine before the LeanIn loop
releases; a reap failure surfaces on the program's outer `IO.Error` channel, wins over the
body result, and is rethrown at the `IO` boundary, while a successful termination preserves
the body result.
-/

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

/-- The first-wins result of the delivery-versus-bracket race: either the child was delivered to
the bracket body, or the bracket settled before delivery. -/
private inductive DeliveryRace where
  | delivered
  | settled (outcome : BracketOutcome)

/-- Delivery race wrapper: await the delivery semaphore and resolve the shared first-wins cell
with `.delivered`. -/
private async def waitDelivery (c : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (delivery : LeanIn.Task.Sync.Semaphore) (winner : LeanIn.Runtime.RawCell DeliveryRace) :
    Unit := do
  let _taken : Unit :=
    await (LeanIn.Async.awaitOp push (LeanIn.Task.Sync.Semaphore.acquire delivery))
  await (LeanIn.Runtime.RawCell.resolve winner .delivered)
  return ()

/-- Bracket race wrapper: await the bracket task's settlement and resolve the shared first-wins
cell with `.settled`. -/
private async def waitBracket (c : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (bracketTask : LeanIn.Task.Task BracketOutcome)
    (winner : LeanIn.Runtime.RawCell DeliveryRace) : Unit := do
  let settled : BracketOutcome :=
    await (LeanIn.Async.awaitOp push (LeanIn.Task.Async.await bracketTask))
  await (LeanIn.Runtime.RawCell.resolve winner (.settled settled))
  return ()

/-- The spawn hook: resolve the spawn plan, assemble the complete child environment, start the
scoped-spawn bracket as a concurrent task, and race child delivery against bracket
settlement. A launch failure maps to the hook's detail string and frees the parked delivery
branch. -/
private async def openChild (push : LeanIn.Task.Item → BaseIO Unit)
    (plan : SpawnPlan) (state : IO.Ref ChildState) : Except String Unit := do
  match resolvePlan plan with
  | .error detail => return .error detail
  | .ok resolved =>
      let argv : List String := resolved.1
      let envDelta : List (String × String) := resolved.2
      match argv with
      | [] => return .error "spawn plan produced an empty argv"
      | head :: tail =>
          let file : String := head
          let args : List String := tail
          let envResult : Except EnvError (Array (String × String)) :=
            await (LeanIn.Async.awaitOp push
              (LeanIn.Task.Async.ofIO (childEnv envDelta)))
          match envResult with
          | .error err => return .error (envErrorDetail err)
          | .ok envArray =>
              let env : Array (String × String) := envArray
              let delivery : LeanIn.Task.Sync.Semaphore :=
                await (LeanIn.Async.awaitOp push
                  (LeanIn.Task.Async.ofIO (LeanIn.Task.Sync.Semaphore.new 0)))
              let finish : LeanIn.Task.Sync.Semaphore :=
                await (LeanIn.Async.awaitOp push
                  (LeanIn.Task.Async.ofIO (LeanIn.Task.Sync.Semaphore.new 0)))
              let bracketTask : LeanIn.Task.Task BracketOutcome :=
                await (LeanIn.Async.awaitOp push
                  (LeanIn.Task.Async.spawn
                    (LeanIn.Net.Process.withSpawn file args.toArray "" (some env)
                      (body := fun process => do
                        let st ← LeanIn.Task.EAsync.ofAsync
                          (LeanIn.Task.Async.ofIO state.get)
                        let reader ←
                          match LeanIn.Net.Process.stdout process with
                          | some stdout =>
                              let created ← LeanIn.Task.EAsync.ofAsync
                                (LeanIn.Task.Async.ofIO
                                  ((LeanIn.Net.BufReader.create
                                    LeanIn.Net.Pipe.connectedStream stdout).toIO))
                              pure (some created)
                          | none => pure none
                        LeanIn.Task.EAsync.ofAsync
                          (LeanIn.Task.Async.ofIO
                            (state.set
                              { st with process := some process, reader := reader }))
                        let push ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.push
                        LeanIn.Task.EAsync.ofAsync
                          (LeanIn.Task.Async.ofIO (delivery.release push))
                        LeanIn.Task.EAsync.ofAsync finish.acquire))))
              let st : ChildState :=
                await (LeanIn.Async.awaitOp push
                  (LeanIn.Task.Async.ofIO state.get))
              let _stored : Unit :=
                await (LeanIn.Async.awaitOp push
                  (LeanIn.Task.Async.ofIO
                    (state.set { st with bracket := some bracketTask, finish := some finish })))
              let winner : LeanIn.Runtime.RawCell DeliveryRace :=
                await (LeanIn.Runtime.RawCell.new)
              let _deliveryCell : LeanIn.Runtime.RawCell (Except IO.Error Unit) :=
                await (waitDelivery.spawn push () push delivery winner)
              let _bracketCell : LeanIn.Runtime.RawCell (Except IO.Error Unit) :=
                await (waitBracket.spawn push () push bracketTask winner)
              let outcome : DeliveryRace :=
                await (LeanIn.Runtime.RawCell.await winner)
              match outcome with
              | .delivered => return .ok ()
              | .settled settled =>
                  let detail : String :=
                    match settled with
                    | .ok (.error err) => processSpawnErrorDetail err
                    | .ok (.ok ()) => "child spawn bracket settled before delivery"
                    | .error ioErr => s!"child spawn bracket failed before delivery: {ioErr}"
                  let _released : Unit :=
                    await (LeanIn.Async.awaitOp push
                      (LeanIn.Task.Async.ofIO (delivery.release push)))
                  return .error detail

/-- Write the whole buffer to `conn` through the connected-stream adapter, advancing by the
count each completed write accepted. A zero accept, an over-reported accept, exhausting the
fuel bound, or a terminal write error becomes the hook's detail string. -/
private async def writeAll
    (stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn)
    (conn : LeanIn.Runtime.Conn) (bytes : ByteArray)
    (off : Nat) (fuel : Nat) (push : LeanIn.Task.Item → BaseIO Unit) :
    Except String Unit := do
  if fuel == 0 then
    return .error s!"write did not complete after {off} of {bytes.size} bytes"
  else
    if off >= bytes.size then
      return .ok ()
    else
      let chunk := bytes.extract off bytes.size
      let outcome : Except IO.Error Nat :=
        await (LeanIn.Async.awaitOp push (stream.write conn chunk))
      match outcome with
      | .error ioErr => return .error s!"write failed at offset {off}: {ioErr}"
      | .ok accepted =>
          if accepted == 0 then
            return .error s!"write accepted zero bytes at offset {off}"
          else
            if accepted > bytes.size - off then
              return .error
                s!"write reported {accepted} accepted bytes for remaining {bytes.size - off}"
            else
              let off := off + accepted
              let fuel := fuel - 1
              recurse

/-- Read one stdout line through the buffered reader under `readLineCap`: a found line is
delivered without its trailing newline, a capped line is a typed read failure without retry,
and a stream end delivers a nonempty remainder as one final line before later reads report
`eof`. A stream read error is a detail string. -/
private async def readLineOnce
    (state : IO.Ref ChildState)
    (reader : LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn)
    (push : LeanIn.Task.Item → BaseIO Unit) :
    Except String SessionRead := do
  let reached : Bool :=
    await (LeanIn.Async.awaitOp push
      (LeanIn.Task.Async.ofIO (do let st ← state.get; pure st.eofReached)))
  if reached then
    return .ok .eof
  else
    let result : Except IO.Error LeanIn.Net.RecvUntilResult :=
      await (LeanIn.Async.awaitOp push
        (LeanIn.Net.BufReader.readLine reader readLineCap))
    match result with
    | .error ioErr => return .error s!"stdout read failed: {ioErr}"
    | .ok .capped =>
        return .error
          s!"stdout line exceeded the read cap of {readLineCap} bytes"
    | .ok (.found bytes) => return .ok (.line bytes)
    | .ok (.eof bytes) =>
        let payload : ByteArray := bytes
        let _marked : Unit :=
          await (LeanIn.Async.awaitOp push
            (LeanIn.Task.Async.ofIO (do
              let st ← state.get
              state.set { st with eofReached := true })))
        if payload.isEmpty then
          return .ok .eof
        else
          return .ok (.line payload)

/-- Race one stdout line read against a live-clock deadline given in milliseconds: the
deadline covers the whole single read, a deadline win is `SessionRead.timedOut`, a completed
read delivers its value, and a machine raise propagates on the hook's `IO.Error` failure
channel. -/
private async def readLineArmed
    (state : IO.Ref ChildState)
    (reader : LeanIn.Net.BufReader IO.Error LeanIn.Runtime.Conn)
    (clock : LeanIn.Runtime.Clock) (ms : Nat)
    (push : LeanIn.Task.Item → BaseIO Unit) :
    Except String SessionRead := do
  let raced : Option (Except IO.Error (Except String SessionRead)) :=
    await (LeanIn.Runtime.timeoutRaw push clock
      (Std.Time.Millisecond.Offset.ofNat ms)
      (readLineOnce.run state reader push))
  match raced with
  | none => return .ok .timedOut
  | some (.ok result) => return result
  | some (.error ioErr) => throw ioErr

/-- Terminate the child through its scoped-spawn bracket: clear the child handle, release the
finish semaphore so the bracket body returns, and await the bracket settlement (which kills
and reaps the child before it settles). A teardown failure is surfaced on the entry's
`IO.Error` failure channel; normal, launch-failure, and already-reaped settlements stay
silent. A missing bracket is a no-op, and a repeated terminate is a no-op. -/
private async def terminateChild (push : LeanIn.Task.Item → BaseIO Unit)
    (state : IO.Ref ChildState) : Unit := do
  let st : ChildState :=
    await (LeanIn.Async.awaitOp push (LeanIn.Task.Async.ofIO state.get))
  match st.bracket with
  | none => return ()
  | some pendingBracket => do
      let bracketTask : LeanIn.Task.Task BracketOutcome := pendingBracket
      let _cleared : Unit :=
        await (LeanIn.Async.awaitOp push
          (LeanIn.Task.Async.ofIO (state.set { st with process := none })))
      match st.finish with
      | some finish =>
          let _released : Unit :=
            await (LeanIn.Async.awaitOp push
              (LeanIn.Task.Async.ofIO (finish.release push)))
          pure ()
      | none => pure ()
      let settled : BracketOutcome :=
        await (LeanIn.Async.awaitOp push (LeanIn.Task.Async.await bracketTask))
      match settled with
      | .ok (.ok ()) => return ()
      | .ok (.error _) => return ()
      | .error ioErr => throw ioErr

/-- Child write entry: read the child state, refuse a missing child or stdin end with the
typed detail, and otherwise write the whole buffer through `writeAll`. -/
private async def hookWrite
    (push : LeanIn.Task.Item → BaseIO Unit)
    (stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn)
    (state : IO.Ref ChildState) (bytes : ByteArray) :
    Except String Unit := do
  let st : ChildState :=
    await (LeanIn.Async.awaitOp push (LeanIn.Task.Async.ofIO state.get))
  match st.process with
  | none => return .error "child is not spawned"
  | some process =>
      match LeanIn.Net.Process.stdin process with
      | some conn =>
          let outcome : Except String Unit :=
            await (writeAll.run stream conn bytes 0 1024 push)
          return outcome
      | none =>
          return .error
            "child stdin is not available (inherited descriptor without a managed pipe end)"

/-- Child read entry: read the child state, refuse a missing child, stdout end, or reader
with the typed detail, and otherwise await the unarmed or armed line read directly. -/
private async def hookReadLine
    (push : LeanIn.Task.Item → BaseIO Unit)
    (state : IO.Ref ChildState)
    (clock : LeanIn.Runtime.Clock) (budget : Option Nat) :
    Except String SessionRead := do
  let st : ChildState :=
    await (LeanIn.Async.awaitOp push (LeanIn.Task.Async.ofIO state.get))
  match st.process with
  | none => return .error "child is not spawned"
  | some process =>
      match LeanIn.Net.Process.stdout process with
      | none =>
          return .error
            "child stdout is not available (inherited descriptor without a managed pipe end)"
      | some _ =>
          match st.reader with
          | none => return .error "child stdout reader is not available"
          | some reader =>
              match budget with
              | none =>
                  let result : Except String SessionRead :=
                    await (readLineOnce.run state reader push)
                  return result
              | some ms =>
                  let result : Except String SessionRead :=
                    await (readLineArmed.run state reader clock ms push)
                  return result

/-- Close the child's stdin through `ConnectedStream.close`; a missing child process or
missing stdin end is a silent no-op, and a close failure is thrown on the `IO.Error`
failure channel. -/
private async def hookCloseStdin
    (push : LeanIn.Task.Item → BaseIO Unit)
    (stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn)
    (state : IO.Ref ChildState) : Unit := do
  let st : ChildState :=
    await (LeanIn.Async.awaitOp push (LeanIn.Task.Async.ofIO state.get))
  match st.process with
  | none => return ()
  | some process =>
      match LeanIn.Net.Process.stdin process with
      | some conn =>
          let outcome : Except IO.Error Unit :=
            await (LeanIn.Async.awaitOp push (stream.close conn))
          match outcome with
          | .ok () => return ()
          | .error ioErr => throw ioErr
      | none => return ()

/-- Build the `HookInterface` over a child launched from `plan`. The `push` field carries
the executor route the guarded `Task.Async` awaitable uses; each hook is a compiled
`async def` entry that drives its action through `push` and returns its typed result or a
raw `IO.Error` on its failure channel; the entries own the mutable child state and are
meant to be driven by one session program on a LeanIn executor. -/
def makeHooks (push : LeanIn.Task.Item → BaseIO Unit) (plan : SpawnPlan) :
    IO HookInterface := do
  let runtimeHooks ← LeanIn.Runtime.Hooks.new
  let clock := LeanIn.Runtime.Clock.live runtimeHooks
  let state ← IO.mkRef ({} : ChildState)
  let stream : LeanIn.Net.ConnectedStream IO.Error LeanIn.Runtime.Conn :=
    LeanIn.Net.Pipe.connectedStream
  pure
    { push := push
    , spawn := openChild push plan state
    , write := hookWrite push stream state
    , readLine := hookReadLine push state clock
    , closeStdin := hookCloseStdin push stream state
    , terminate := terminateChild push state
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
private async def pumpUntilSettled (ops : HookInterface) (state : SessionDriverState) :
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
private async def driveSession (ops : HookInterface) (config : SessionRunConfig) :
    SessionDriverState raises SessionError := do
  let state : SessionDriverState := await (Session.handshake.run ops)
  let submitted : SessionDriverState :=
    await (Session.send.run ops state (.prompt config.prompt))
  let settled : SessionDriverState :=
    await (pumpUntilSettled.run ops submitted)
  let torn : SessionDriverState :=
    await (Session.teardown.run ops config.shutdownDeadlineMs settled)
  return torn

/-- The session program as a compiled `async def` machine: its first top-level item is the
single `finally do` terminate finalizer, which awaits `ops.terminate` through `awaitOp push`
and surfaces an `IO.Error` reap failure by throwing; the body awaits the `driveSession`
machine and returns its typed result as `Except SessionError SessionDriverState`. -/
private async def sessionProgram (ops : HookInterface)
    (push : LeanIn.Task.Item → BaseIO Unit) (config : SessionRunConfig) :
    Except SessionError SessionDriverState := do
  finally do
    let outcome : Except IO.Error Unit :=
      await (LeanIn.Async.awaitOp push ops.terminate)
    match outcome with
    | .ok () => return ()
    | .error ioErr => throw ioErr
  let result : Except SessionError SessionDriverState :=
    await (LeanIn.Async.awaitOp push (driveSession ops config))
  return result

/-- Run one prompt session against a child spawned from `config.spawn`: build the hooks,
create the single-worker LeanIn executor, and drive the session lifecycle to completion with
`LeanIn.Runtime.run`. The program's typed result is returned as
`Except SessionError SessionDriverState`: the drive machine's typed raises deliver through
that value (a raw hook `IO.Error` maps into `SessionError.hookFailed` exactly once via
`IntoRaise`), and the child is reaped with `terminate` on every program exit through the
session program's top-level `finally do` terminate finalizer (compiled to its own machine
family with counted cleanup) before the loop releases. The program's outer `IO.Error`
channel carries only a reap failure from the finalizer; that failure is surfaced instead of
the result and rethrown at the `IO` boundary. -/
def runSession (config : SessionRunConfig) :
    IO (Except SessionError SessionDriverState) := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push config.spawn
  match ← LeanIn.Runtime.run executor (sessionProgram hooks push config) with
  | .ok result => pure result
  | .error ioErr => throw ioErr
