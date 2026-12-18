import OmpRpc.Session
import OmpRpc.Wire

/-!
# Scripted stream transport hooks

A second `HookInterface` implementation that serves a session over a scripted,
in-memory bidirectional stream: no LeanIn executor, no live clock, and no process.
The read side serves the scripted transcript raw bytes, formatted like the fake-child
fixtures under `tests/transport/fixtures/`; the write side appends each accepted frame to
a recorded write log; `closeStdin` and `terminate` are recorded as lifecycle events. Each
entry completes synchronously from plain `IO` through `Task.EAsync.ofAsync`; the record's
`push` route is a non-scheduling stub because no entry schedules work.

## Public names

- `StreamEvent` — one recorded lifecycle hook call: `spawn`, `closeStdin`, or
  `terminate`.
- `StreamState` — the mutable state a hooks record owns: the unconsumed transcript
  suffix (`pending`), whether end of stream was reached (`eofReached`), whether the
  frame source is spawned (`spawned`), whether the write side is closed (`closed`),
  whether the frame source was terminated (`terminated`), the recorded write log
  (`writeLog`, one entry per accepted `write` call in order), and the ordered lifecycle
  event log (`events`).
- `StreamHooks` — the pair `makeStreamHooks` returns: the `HookInterface` record
  (`hooks`) and the `IO.Ref StreamState` (`state`) holding the scripted stream and its
  recorded outcomes.
- `makeStreamHooks (transcript : ByteArray) : IO StreamHooks` — builds one hooks
  record over the given transcript bytes. The script parameter is the raw transcript
  bytes, so a check can feed a fixture's contents directly.

## State and refusal routes

A fresh hooks record is not spawned: `write` and `readChunk` before `spawn` are
refused with the typed detail `"frame source is not spawned"`, while `closeStdin`
and `terminate` before spawn change no stream state (their lifecycle events are still
logged, like every accepted call). A successful `spawn` marks the source spawned and
logs a `spawn` event; a repeated spawn before termination succeeds without starting
anything new, and a spawn after termination is refused with the typed detail
`"frame source is terminated"`.

An accepted `write` appends the bytes verbatim to `writeLog` and succeeds; once
`closeStdin` closes the write side, a later `write` is refused with the typed
detail `"frame sink is closed"`. `closeStdin` does not disturb the read side, so the
remaining transcript can still drain after close. `terminate` clears the spawned
state and marks the source terminated (later writes and reads are refused as not
spawned); repeating it changes no stream state (the repeat is still logged), and a
terminate before spawn leaves the source unspawned so a later spawn still succeeds.
Every accepted close and terminate call is appended to `events`.

## Read contract

`readChunk` implements the `HookInterface` contract over the transcript bytes:

- Raw chunk slices: each read returns the next slice of at most 4096 unconsumed bytes
  from `StreamState.pending` as `SessionRead.chunk`, retaining the unconsumed suffix in
  `pending` for later reads. The hook performs no line framing, cap check, newline
  stripping, or EOF-remainder handling; those are owned by `OmpRpc.Session`'s framing
  state.
- End of stream: when `pending` is empty the read sets `eofReached` and reports
  `SessionRead.eof`; every later read also reports `eof` without consuming anything.
- Armed budget: the `Option Nat` budget is accepted, but with instantaneous scripted
  delivery a deadline never expires, so an armed read returns the same result as an
  unarmed read and never reports `SessionRead.timedOut`.
- Typed failures: read failures are detail strings in `Except`, never a `SessionRead`
  value.

The outer `IO.Error` failure channel of every entry is unused: the scripted stream
operations cannot fail outside the typed value channel.
-/

/-- One recorded lifecycle hook call on a scripted stream. -/
inductive StreamEvent where
  /-- A spawn call was accepted. -/
  | spawn
  /-- A closeStdin call was accepted. -/
  | closeStdin
  /-- A terminate call was accepted. -/
  | terminate
  deriving BEq, DecidableEq, Repr, Inhabited

/-- Mutable state owned by one scripted stream's hooks. -/
structure StreamState where
  /-- Unconsumed transcript bytes retained across reads. -/
  pending : ByteArray := ByteArray.empty
  /-- Whether end of stream was reached and its remainder handled. -/
  eofReached : Bool := false
  /-- Whether the frame source has been spawned. -/
  spawned : Bool := false
  /-- Whether the write side has been closed. -/
  closed : Bool := false
  /-- Whether the frame source has been terminated. -/
  terminated : Bool := false
  /-- The recorded write log, one entry per accepted write call in order. -/
  writeLog : List ByteArray := []
  /-- The ordered lifecycle event log. -/
  events : List StreamEvent := []
  deriving BEq, Inhabited

/-- A scripted stream's hook record together with the ref holding its state. -/
structure StreamHooks where
  /-- The `HookInterface` entries over the scripted stream. -/
  hooks : HookInterface
  /-- The ref holding the consumed transcript and recorded outcomes. -/
  state : IO.Ref StreamState

/-- The bounded raw chunk slice size served per scripted read. -/
private def streamChunkBytes : Nat := 4096

/-- Read the next raw slice from the scripted transcript: a nonempty slice of at most
`streamChunkBytes` bytes is delivered as `.chunk` with the suffix retained in `pending`;
an exhausted transcript sets `eofReached` and reports `.eof` (idempotently). -/
private def readStreamChunk (state : IO.Ref StreamState) (st : StreamState) :
    IO (Except String SessionRead) := do
  if st.eofReached then
    pure (.ok .eof)
  else if st.pending.isEmpty then
    state.set { st with eofReached := true }
    pure (.ok .eof)
  else
    let count := min streamChunkBytes st.pending.size
    let chunk := st.pending.extract 0 count
    let suffix := st.pending.extract count st.pending.size
    state.set { st with pending := suffix }
    pure (.ok (.chunk chunk))

/-- Build a `HookInterface` over a scripted bidirectional stream initialized with the raw
transcript bytes. The read side consumes the `\n`-delimited transcript, the write side
records accepted writes, and close/terminate calls are recorded as lifecycle events. -/
def makeStreamHooks (transcript : ByteArray) : IO StreamHooks := do
  let state ← IO.mkRef ({ pending := transcript } : StreamState)
  let hooks : HookInterface :=
    { push := fun _ => pure ()
    , spawn := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if st.terminated then
          pure (.error "frame source is terminated")
        else
          state.set { st with spawned := true, events := st.events ++ [.spawn] }
          pure (.ok ()))
    , write := fun bytes => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if !st.spawned then
          pure (.error "frame source is not spawned")
        else if st.closed then
          pure (.error "frame sink is closed")
        else
          state.set { st with writeLog := st.writeLog ++ [bytes] }
          pure (.ok ()))
    , readChunk := fun _budget => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if !st.spawned then
          pure (.error "frame source is not spawned")
        else do
          let result ← readStreamChunk state st
          pure result)
    , closeStdin := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if st.spawned then
          state.set { st with closed := true, events := st.events ++ [.closeStdin] }
        else
          state.set { st with events := st.events ++ [.closeStdin] }
        pure ())
    , terminate := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if st.spawned then
          let next := { st with spawned := false, terminated := true, closed := true, events := st.events ++ [.terminate] }
          state.set next
        else
          state.set { st with events := st.events ++ [.terminate] }
        pure ())
    }
  pure { hooks := hooks, state := state }
