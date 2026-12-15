import OmpRpc.Engine
import OmpRpc.Wire

/-!
# Session lifecycle driver

The one-prompt session lifecycle over injected hooks. All process effects — spawning the
child, writing a frame, reading a line with an optional deadline budget, closing stdin,
and terminating the child — go through the caller-supplied `SessionHooks`, so the driver
is monad-polymorphic and composes typed hook results only.

The driver walks the lifecycle in order: spawn, the ready/negotiate handshake, prompt
submission, intake until settlement, stdin close, drain to EOF, and terminate. Each
incoming line is decoded with `decodeFrame` under the engine state's advertised frame
limit and fed to `Engine.step`; every engine reply is written immediately after the step
that produced it, as one encoded JSONL line including its trailing newline. Every engine
outcome — including message streaming outcomes such as `messageDelivered` and
`messageMismatch` — is appended to `SessionSummary.outcomes` in order and surfaced
untouched; the driver applies no filtering or rewriting to outcomes.

Framing: each hook write receives one encoded frame's bytes including the trailing
newline; each read line returns one JSONL line's bytes without its newline. The ready and
prompt intake reads are unarmed (`none`). Drain reads are armed with
`SessionConfig.shutdownDeadlineMs`; the hook owns the clock and reports expiry as
`SessionRead.timedOut`, which ends the run as `SessionError.shutdownDeadlineExpired`. A
`timedOut` reported for an unarmed read is a hook contract violation and surfaces as
`SessionError.readFailed`.

Recoverable versus fatal: a single-line `decodeFrame` failure (any `WireError`) is
recoverable — it is recorded in the summary's `parseErrors` and intake continues. An
`Engine.step` refusal (chunk-sequence violation, wire failure on reassembled bytes,
unsupported protocol, or a duplicate ready frame) is fatal `SessionError.engineFailed`.
An EOF before settlement is fatal `SessionError.unexpectedEof`; an EOF during the drain
is the drain's normal terminator.

Cleanup: `terminate` runs exactly once whenever spawn succeeded — after the drain
reaches EOF on normal completion, or immediately after any fatal outcome. It never runs
when spawn failed.
-/

/-- One result of a hook read: a complete JSONL line's bytes without its trailing
newline, end of stream, or an expired armed deadline. -/
inductive SessionRead where
  /-- One line's bytes, trailing newline excluded. -/
  | line (bytes : ByteArray)
  /-- The stream reached end of file. -/
  | eof
  /-- An armed read's deadline expired before a line arrived. -/
  | timedOut
  deriving BEq, Inhabited

/-- A typed failure of the session lifecycle. The constructor names the failing phase;
the detail string carries the hook's message where a hook failed. -/
inductive SessionError where
  /-- The spawn hook failed to start the child. -/
  | spawnFailed (detail : String)
  /-- The write hook failed to write a frame. -/
  | writeFailed (detail : String)
  /-- The read hook failed, including a `timedOut` result on an unarmed read. -/
  | readFailed (detail : String)
  /-- The engine refused a frame or a request. -/
  | engineFailed (error : EngineError)
  /-- End of stream before the session settled. -/
  | unexpectedEof
  /-- A drain read armed with the shutdown deadline reported `timedOut`. -/
  | shutdownDeadlineExpired
  deriving BEq, Repr, Inhabited

/-- Configuration for one prompt lifecycle. `shutdownDeadlineMs` is the budget handed to
each drain-phase read; the hook, not the driver, owns the clock. -/
structure SessionConfig where
  /-- Parameters of the single `prompt` command the session submits. -/
  prompt : PromptParams
  /-- Deadline budget in milliseconds handed to each drain read. -/
  shutdownDeadlineMs : Nat
  deriving BEq, Inhabited

/-- The accumulated result of a completed session lifecycle. -/
structure SessionSummary where
  /-- All engine outcomes across the run, in order. -/
  outcomes : List EngineOutcome
  /-- Typed recoverable decode failures, in order. -/
  parseErrors : List WireError
  /-- The final engine state. -/
  state : EngineState
  deriving BEq, Inhabited

/-- The injected hooks through which the driver performs every process effect. -/
structure SessionHooks (m : Type → Type) [Monad m] where
  /-- Start the child; a failure stops the lifecycle before any other hook runs. -/
  spawn : m (Except String Unit)
  /-- Write one encoded frame's bytes including its trailing newline, verbatim. -/
  write : ByteArray → m (Except String Unit)
  /-- Read one JSONL line's bytes with its newline excluded. `none` is an unarmed intake
  read; `some budget` is a drain read armed with that many milliseconds. -/
  readLine : Option Nat → m (Except String SessionRead)
  /-- Close the child's standard input. -/
  closeStdin : m Unit
  /-- Best-effort reap of the child. -/
  terminate : m Unit

namespace Session

private def unarmedTimeoutDetail : String :=
  "read hook returned timedOut for an unarmed read"

/-- Whether the ready/negotiate handshake is complete: negotiation launched and the
negotiate reply written and correlated. -/
private def handshakeComplete (state : EngineState) : Bool :=
  state.negotiated && state.pendingCommands.isEmpty

/-- The pure result of decoding and stepping one incoming line. -/
private inductive IntakeDecision where
  /-- A recoverable decode failure to record; intake continues. -/
  | parseError (error : WireError)
  /-- Engine outcomes, replies to write in order, and the next state. -/
  | stepped (outcomes : List EngineOutcome) (replies : List Frame)
      (state : EngineState)
  /-- A fatal refusal. -/
  | fatal (error : SessionError)

/-- Decode one incoming line under the state's advertised frame limit and step the
engine: a decode failure is recoverable, an engine refusal is fatal. -/
private def processFrame (state : EngineState) (bytes : ByteArray) : IntakeDecision :=
  match decodeFrame state.maxFrameBytes bytes with
  | .error error => .parseError error
  | .ok frame =>
      match Engine.step state frame with
      | .error error => .fatal (.engineFailed error)
      | .ok step =>
          .stepped step.outcomes step.replies step.state

/-- Write encoded frames one at a time, stopping at the first hook failure. -/
private def writeFrames [Monad m] (hooks : SessionHooks m) :
    List Frame → m (Except SessionError Unit)
  | [] => pure (.ok ())
  | frame :: rest => do
      match ← hooks.write (String.toUTF8 (encodeFrame frame ++ "\n")) with
      | .error detail => pure (.error (.writeFailed detail))
      | .ok () => writeFrames hooks rest

/-- Intake unarmed reads until `stop` holds on the current engine state, recording
outcomes and recoverable decode failures and writing every engine reply immediately. -/
private partial def intakeUnarmed [Monad m] (hooks : SessionHooks m)
    (stop : EngineState → Bool) (summary : SessionSummary) :
    m (Except SessionError SessionSummary) := do
  if stop summary.state then
    pure (.ok summary)
  else
    match ← hooks.readLine none with
    | .error detail => pure (.error (.readFailed detail))
    | .ok .eof => pure (.error .unexpectedEof)
    | .ok .timedOut => pure (.error (.readFailed unarmedTimeoutDetail))
    | .ok (.line bytes) =>
        match processFrame summary.state bytes with
        | .parseError error =>
            intakeUnarmed hooks stop
              { summary with parseErrors := summary.parseErrors ++ [error] }
        | .fatal error => pure (.error error)
        | .stepped outcomes replies state =>
            match ← writeFrames hooks replies with
            | .error error => pure (.error error)
            | .ok () =>
                intakeUnarmed hooks stop
                  { summary with
                    outcomes := summary.outcomes ++ outcomes
                    state := state }

/-- Drain the stream with each read armed with `budget`: EOF completes the drain,
`timedOut` fails with the shutdown deadline error, and lines are decoded and stepped like
intake. -/
private partial def drainToEof [Monad m] (hooks : SessionHooks m)
    (budget : Nat) (summary : SessionSummary) :
    m (Except SessionError SessionSummary) := do
  match ← hooks.readLine (some budget) with
  | .error detail => pure (.error (.readFailed detail))
  | .ok .eof => pure (.ok summary)
  | .ok .timedOut => pure (.error .shutdownDeadlineExpired)
  | .ok (.line bytes) =>
      match processFrame summary.state bytes with
      | .parseError error =>
          drainToEof hooks budget
            { summary with parseErrors := summary.parseErrors ++ [error] }
      | .fatal error => pure (.error error)
      | .stepped outcomes replies state =>
          match ← writeFrames hooks replies with
          | .error error => pure (.error error)
          | .ok () =>
              drainToEof hooks budget
                { summary with
                  outcomes := summary.outcomes ++ outcomes
                  state := state }

/-- Terminate the child after a fatal outcome once spawn succeeded. -/
private def failAfterSpawn [Monad m] (hooks : SessionHooks m)
    (error : SessionError) : m (Except SessionError SessionSummary) := do
  hooks.terminate
  pure (.error error)

/-- Run one prompt through the full session lifecycle: spawn, the ready/negotiate
handshake, prompt submission, intake until settlement, stdin close, drain to EOF, and
terminate.

A spawn failure surfaces as `SessionError.spawnFailed` without running any other hook.
Once spawn succeeded, any fatal failure terminates the child before returning, and
normal completion terminates it after the drain reaches EOF. Recoverable decode failures
accumulate in `SessionSummary.parseErrors` while the lifecycle continues. -/
partial def run [Monad m] (hooks : SessionHooks m) (config : SessionConfig) :
    m (Except SessionError SessionSummary) := do
  let initial : SessionSummary :=
    { outcomes := [], parseErrors := [], state := EngineState.new }
  match ← hooks.spawn with
  | .error detail => pure (.error (.spawnFailed detail))
  | .ok () =>
      match ← intakeUnarmed hooks handshakeComplete initial with
      | .error error => failAfterSpawn hooks error
      | .ok summary =>
          match Engine.submit summary.state (.prompt config.prompt) with
          | .error error => failAfterSpawn hooks (.engineFailed error)
          | .ok (frame, state) =>
              match ← writeFrames hooks [frame] with
              | .error error => failAfterSpawn hooks error
              | .ok () =>
                  match ← intakeUnarmed hooks (fun s => s.settled)
                      { summary with state := state } with
                  | .error error => failAfterSpawn hooks error
                  | .ok summary =>
                      hooks.closeStdin
                      match ← drainToEof hooks config.shutdownDeadlineMs summary with
                      | .error error => failAfterSpawn hooks error
                      | .ok summary =>
                          hooks.terminate
                          pure (.ok summary)

end Session
