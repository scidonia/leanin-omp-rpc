import OmpRpc.Session
import OmpRpc.Wire

/-!
# Scripted stream transport hooks

A second `HookInterface` implementation that serves a session over a scripted,
in-memory bidirectional stream: no LeanIn executor, no live clock, and no process.
The read side consumes a scripted transcript of JSONL lines, byte-format identical to
the fake-child fixtures under `tests/transport/fixtures/`; the write side appends each
accepted frame to a recorded write log; `closeStdin` and `terminate` are recorded as
lifecycle events. Each entry completes synchronously from plain `IO` through
`Task.EAsync.ofAsync`; the record's `push` route is a non-scheduling stub because no entry
schedules work.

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
  record over the given transcript bytes. The script parameter is the raw transcript,
  delimited by `\n`, so a check can feed a fixture's contents directly.

## State and refusal routes

A fresh hooks record is not spawned: `write` and `readLine` before `spawn` are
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

`readLine` implements the `HookInterface` contract over the transcript bytes:

- Mandatory cap: reads use the cap `defaultMaxFrameBytes`, the wire protocol's default
  maximum frame size. A line that reaches the cap without a newline is refused with the
  typed detail `"stream line exceeded the read cap of 1048576 bytes"` (the cap value in
  the detail) and never retried; the transcript suffix is left unconsumed.
- Suffix retention: the hook state owns the unconsumed transcript suffix across reads,
  so bytes after a line terminator belong to the next read without a second buffer.
- Trailing newline: the returned line excludes its terminating `\n`; at most one `\r`
  immediately before it is stripped as well, while a bare `\r` stays line content.
- End of stream (lenient): at end of stream a nonempty remainder is delivered once as a
  final line byte-for-byte (a bare `\r` at its end is preserved), and every later read
  reports `eof`; an empty remainder reports `eof` directly.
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

/-- The mandatory line cap in bytes, mirroring the wire protocol's default maximum frame
size (`defaultMaxFrameBytes`). A line that reaches the cap without a newline is refused
as a typed read failure rather than retried. -/
private def streamLineCap : Nat := defaultMaxFrameBytes

/-- Find the first `\n` at or before `limit` bytes of `bytes`, skipping the rest. -/
private partial def findNewlineFrom (bytes : ByteArray) (bound i : Nat) : Option Nat :=
  if i >= bound then
    none
  else if bytes.get! i == 0x0A then
    some i
  else
    findNewlineFrom bytes bound (i + 1)

/-- Find the index of the first `\n` among the first `min limit bytes.size` bytes. -/
private def findNewline (bytes : ByteArray) (limit : Nat) : Option Nat :=
  findNewlineFrom bytes (min limit bytes.size) 0

/-- Read one line from the scripted transcript under the mandatory cap: a found line is
delivered without its trailing newline (`\r\n` stripped, bare `\r` preserved), a capped
line is a typed failure without consuming the suffix, and end of stream delivers a
nonempty remainder once as a final line before later reads report `eof`. -/
private def readStreamLine (state : IO.Ref StreamState) (st : StreamState) :
    IO (Except String SessionRead) := do
  if st.eofReached then
    pure (.ok .eof)
  else if st.pending.isEmpty then
    state.set { st with eofReached := true }
    pure (.ok .eof)
  else
    match findNewline st.pending streamLineCap with
    | some index =>
        let raw := st.pending.extract 0 index
        let line :=
          if raw.size > 0 && raw.get! (raw.size - 1) == 0x0D then
            raw.extract 0 (raw.size - 1)
          else
            raw
        state.set { st with pending := st.pending.extract (index + 1) st.pending.size }
        pure (.ok (.line line))
    | none =>
        if st.pending.size < streamLineCap then
          state.set { st with pending := ByteArray.empty, eofReached := true }
          pure (.ok (.line st.pending))
        else
          pure (.error
            s!"stream line exceeded the read cap of {streamLineCap} bytes")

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
    , readLine := fun _budget => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if !st.spawned then
          pure (.error "frame source is not spawned")
        else do
          let result ← readStreamLine state st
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
