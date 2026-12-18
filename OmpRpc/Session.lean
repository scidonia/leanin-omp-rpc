import OmpRpc.Engine
import OmpRpc.Value
import OmpRpc.Wire
import LeanIn.Async

/-!
# Async long-lived session driver core

The pure core of the wide async driving primitives over one long-lived omp session. A
`SessionDriverState` wraps the pure `EngineState` with the driver-side submission registry,
the queued observation events, and stretch/teardown bookkeeping. `Session.submit` is
pure and non-blocking: it renders one caller-facing tier-1 command with an
engine-assigned correlation id and registers its correlation, returning the frame
immediately. `Session.step` consumes one decoded incoming frame through `Engine.step`
and appends typed observation events to the state queue without blocking.

Correlation is id-owned end to end. `Engine.submit` renders `prompt` and `bash` (so the
prompt table and the bash capability withholding stay in the engine); every other
caller-facing command is rendered here from its public `Frame` constructor with an id
from `EngineState.nextId` and registered by appending to `EngineState.pendingCommands`
(and, for `abort_and_prompt`, the pending-prompt table so its `prompt_result` correlates
the same way a `prompt`'s does). The engine's `correlatedResponse` outcome stays the
response path; the driver maps each response onto its submission record in the
driver-side registry and emits exactly one completion or typed failure event per id.
A duplicate terminator for an id already finished surfaces as a stale-completion event,
never a second completion. Success responses are classified against a driver-side bind
table mirroring the wire decoder's per-command response-data mapping: a success response
whose decoded data does not bind to the submitted command's declared payload family
emits a typed `completionRefused` event naming the command and the refusal detail
instead of `completed`, while responses for commands outside the table pass through and
`failure` responses keep their `failed` event. Uncorrelated frames pass through as an
observation. Engine yield, settled, and message-streaming outcomes — including each raw
`messageDelta` event — pass through as typed queued events. Engine tier-3 envelope
outcomes pass through as `tier3Event` events carrying the event kind and the raw frame
JSON unchanged.

The decoded payload of a `completed` event is also available as a typed value.
`Session.completedData?` returns the decoded `ResponseData`, and one
`Session.completed<Family>?` accessor covers each distinct response-data payload family
reachable from non-prompt tier-1 commands. Each accessor binds three things: the
event's submitted command name, the response frame's own command name (which must match
it), and the response payload constructor. For example, `Session.completedSessionState?`
yields the `SessionState` of a `get_state` completion and `none` for any other command
or payload family. Families shared by several commands (`completedEnabled?` for
`set_slow_mode` and `set_ask_dialog`, `completedCancellation?` for `new_session`,
`switch_session`, and `cancel_subagent`) bind the declared command set. No-data ack
commands expose their typed shape through `Session.completedAck?`, which yields
`some ()` only for a success completion from `steer`, `follow_up`, `abort`, `resume`,
`abort_bash`, `set_steering_mode`, `set_follow_up_mode`, `set_interrupt_mode`,
`set_auto_compaction`, `set_auto_retry`, `abort_retry`, `set_thinking_level`,
`set_session_name`, `steer_subagent`, or `set_label` whose response carries the
`noData` payload family, and `none` otherwise; `abort_and_prompt` stays outside that
set under the prompt fence. The raw response frame remains on `SessionEvent.completed`.

The engine's settled flag is sticky for a single prompt lifecycle; the driver owns
settlement stretches per stretch in its own bookkeeping. A fresh prompt (or
`abort_and_prompt`) opens a stretch, re-arms the engine's settlement observation
through the public `EngineState.settled` field, and records its id in
`stretchOpeners`; a second opener under an open stretch is additional settleable work,
not a re-arm. The engine's settled event closes the stretch once and clears the
openers, and steering activity submitted while the stretch is open neither closes nor
re-arms it. A rejected opener removes its id from `stretchOpeners` without a separate
event, and the stretch closes when the last outstanding opener's failure leaves none;
failures of non-opening commands leave the stretch untouched.

Abort and cancellation are reported, not decided: the library ships no driving policy
for when to abort. An abort command's own response completes that submission once under
its correlation id and is not a settlement event; it never closes a stretch itself. A
stretch closes only on the settlement observation — a `prompt_result` with `status`
aborted and `sessionSettled := true` (as the engine emits `promptCompleted` then
`settled`), or a following `session_settled` — so an aborted prompt's terminal result
and any deferred settlement are still observed. While a prompt still awaits its
terminal result, a bare `session_settled` frame is the deferred twin of an earlier
settlement: the engine swallows it before any outcome reaches the driver, so a stretch
re-armed by a new prompt closes only on its own opener's terminal outcome. An aborted
prompt's `prompt_result` with `sessionSettled := false` leaves the stretch open until
the settlement arrives.
Aborts leave `stretchOpeners` untouched: an abort is not an opener failure, and the
opener's terminal `prompt_result` is settlement-capable. `abort_bash`, the
`abort_and_*` family, and `cancel_subagent` submit and complete under the same
exactly-once correlation, and a cancelled `bash` submission completes once without
disturbing the session.

Over the injected `HookInterface` entries the machine driver spawns a frame source
and walks the ready/negotiate handshake once (`Session.handshake`), writes bytes for
caller commands non-blockingly (`Session.send`), and admits one incoming framed line per
caller-driven `Session.pump` call. The hook yields raw child-stdout byte chunks; line
framing under the mandatory byte cap (`defaultMaxFrameBytes`), suffix retention, newline
handling, and the lenient EOF remainder live in `SessionDriverState.framing` and one
shared framing-and-intake routine serves handshake, pump, waits, drain and attach. Each
framed line is decoded under the state's advertised frame limit and stepped through
`Session.step`; engine replies are written immediately as one encoded JSONL line
including its trailing newline, recoverable decode failures accumulate in
`SessionDriverState.parseErrors`, and engine refusals surface typed as a raised
`SessionError`.

The wait combinators `Session.awaitEvent`, `Session.awaitCompletion`, and
`Session.awaitPromptSettlement` select over the same queued event stream and pump
incoming lines until a match arrives. Each consumes only the matched event, preserving
every other queued event in emission order. `awaitEvent` returns the first queued event
satisfying a caller predicate. `awaitCompletion` returns the terminal completion event
for a correlation id and never a stale terminator, refusing unknown or already-consumed
ids typed. `awaitPromptSettlement` requires its prompt id to be an active stretch opener
at invocation, accepts only a `.settled` event emitted after the wait began so an older
buffered settlement cannot satisfy it, and refuses a rejected target prompt typed. A
torn-down state with no queued match raises a typed refusal without another hook read,
and end of stream ends a wait with a typed refusal rather than re-reading.

`Session.attach` binds a rehydrated driver state to a freshly spawned frame source: it
spawns the frame source, clears the rehydrated engine's `negotiated` flag so the frame
source's `ready` frame re-runs the ready/negotiate handshake against the existing
pending tables, then submits `open_session` for the requested session id and verifies
the completion's decoded `OpenSessionResult.sessionId` matches it. Every other
rehydrated field passes through unchanged, so in-flight commands and prompts resume by
correlation without re-submission. A frame source that does not report the requested
session id is refused typed as `SessionError.attachSessionUnknown`. A state already
torn down is refused typed as `SessionError.submissionAfterTeardown` before any hook
runs, including the spawn: the guard is attach's precondition on the rehydrated state,
while the constructor is the submission path's own refusal.

`Session.snapshot` serializes the rehydratable fields of a `SessionDriverState` to JSON
and `Session.restore` rebuilds the state from that JSON: the engine's frame limit, next
correlation id, pending command and prompt tables, negotiated/capability/settled flags,
the assembler's reassembly cap, the in-flight message assemblies, the driver-side
submission registry, the settlement stretch and openers, the teardown flag, and the
unconsumed framing buffer with its scan cursor. Each in-flight assistant message
travels as the wire encoding of a `message_end` frame and is recovered through the
public frame codec. A snapshot is valid only between complete intakes: a state whose
chunk assembler holds a pending sequence cannot be captured faithfully
(`ChunkAssembler.pending` is private), so restore resets the assembler to idle at the
recorded reassembly cap. The queued observation events and typed parse errors are
ephemeral and restore empty; the accumulator is rebuilt from the recorded message
assemblies through `apply` over `.done` events, preserving entry order.
Rebuilding through `.done` renumbers each restored assembly's content blocks from
zero, so if the original stream used non-contiguous `contentIndex` values, subsequent
deltas for that message target the renumbered blocks and the rebuilt assembly diverges;
`message_end` remains authoritative and the engine's existing `messageMismatch`
observation reports the divergence. Snapshots are exact for contiguous streams (the
protocol's real shape, anchored by SS28-SS29).

Teardown is precondition-guarded, never internally polling toward settlement:
`Session.teardown` refuses typed while a settlement stretch is open or after teardown
completed, with no hook call. After the final settle it closes the write side, drains
the remaining lines to EOF under the caller's armed read budget, tears down the frame
source exactly once (also after a fatal drain outcome), and marks the state torn down
so every further submission is refused typed. The library ships no connector, no
workflow, and no driving policy.

`SessionDriverState` is the driver's running state; `SessionState` (in `OmpRpc.Value`) is
the protocol's `get_state` snapshot.

The driver layer compiles to `async def` machines over the injected hook interface with
a typed raise channel whose raise type is `SessionError`.
-/

/-- One result of a hook read: raw stream bytes, end of stream, or an expired armed
deadline. -/
inductive SessionRead where
  /-- One nonempty raw byte chunk in stream order, with no framing, cap, newline, or
  suffix handling applied. -/
  | chunk (bytes : ByteArray)
  /-- The stream reached end of file. -/
  | eof
  /-- An armed read's deadline expired before a chunk arrived; the deadline wraps the
  whole single chunk wait. -/
  | timedOut
  deriving BEq, Inhabited

/-- The machine route's injected hook entries plus the push route that starts them. A
`HookInterface` implementation supplies the transport contract — whatever carries the
frames — through five machine-typed entries and a route field:

- `push` is the executor route (`LeanIn.Task.Item → BaseIO Unit`) the guarded
  `Task.Async` awaitable uses to start each entry; a synchronous implementation whose
  entries complete inline supplies a non-scheduling route.
- `spawn` spawns a frame source (or binds an already-created one) and reports
  `Except String Unit`; a refusal detail surfaces as `SessionError.spawnFailed`.
- `write` writes the given bytes verbatim to the frame sink, including a frame's
  trailing newline, and reports `Except String Unit`; a refusal detail surfaces as
  `SessionError.writeFailed`.
- `readChunk` reads the next raw byte chunk under the optional armed budget and reports
  `Except String SessionRead`; a read-failure detail surfaces as
  `SessionError.readFailed`.
- `closeStdin` closes the write side so no further bytes are written.
- `terminate` tears down the frame source.

Every entry is a `LeanIn.Task.EAsync IO.Error` computation: its value payload carries the
typed result or typed refusal, and its failure channel carries a raw `IO.Error` from the
entry's step or from an item it pushes. The `HookOp` operation type and the private
`Awaitable` instance below route each consumer operation through
`LeanIn.Async.Machine.awaitOp ops.push`, mapping an entry's `.error ioErr` to the
machine's failure channel and resuming with the value on `.ok`.

Every implementation must satisfy the `readChunk` contract:

- Raw chunk delivery: each call yields the next nonempty raw byte chunk in stream order;
  an implementation has no line buffer, no newline stripping, no suffix retention, and no
  read cap. An empty chunk is no progress and is re-read.
- End of stream: at stream end the hook reports `eof`, and subsequent reads report `eof`
  again. Any buffered unterminated remainder is delivered by the driver's framing state
  byte-for-byte as a final line before a later read observes `eof`.
- Armed budget: an armed read's budget wraps the whole single wait for the next chunk
  (one hook call, not each underlying carrier refill) in one deadline, and expiry before
  a chunk arrives yields `SessionRead.timedOut`; an unarmed read has no deadline.
- Typed failures: a read failure is the `Except` error's detail string, never a
  `SessionRead` value.

The entries are invoked sequentially by the driver; no concurrent per-direction operation
is required or observable. -/
structure HookInterface where
  push : LeanIn.Task.Item → BaseIO Unit
  spawn : LeanIn.Task.EAsync IO.Error (Except String Unit)
  write : ByteArray → LeanIn.Task.EAsync IO.Error (Except String Unit)
  readChunk : Option Nat → LeanIn.Task.EAsync IO.Error (Except String SessionRead)
  closeStdin : LeanIn.Task.EAsync IO.Error Unit
  terminate : LeanIn.Task.EAsync IO.Error Unit

/-- The typed operation GADT for `HookInterface`; each constructor carries its hook's
value-channel result type. -/
private inductive HookOp : Type → Type where
  | spawn : HookOp (Except String Unit)
  | write : ByteArray → HookOp (Except String Unit)
  | readChunk : Option Nat → HookOp (Except String SessionRead)
  | closeStdin : HookOp Unit
  | terminate : HookOp Unit

/-- Route one hook entry through the guarded LeanIn `Task.Async` awaitable on `push`,
resuming the machine with the entry's value and delivering a raw `IO.Error` from the
entry's failure channel to the machine failure channel. -/
private def awaitHook {R : Type} (push : LeanIn.Task.Item → BaseIO Unit)
    (task : LeanIn.Task.EAsync IO.Error R)
    (resume : R → IO Unit) (fail : IO.Error → IO Unit) : IO Unit :=
  LeanIn.Async.Machine.awaitOp push task
    (fun result =>
      match result with
      | .ok value => resume value
      | .error ioErr => fail ioErr)
    fail

/-- Awaitable classification for the hook operations, routing each `HookOp` to its
entry on the injected `HookInterface` through the guarded `Task.Async` awaitable. -/
private instance : LeanIn.Async.Machine.Awaitable HookInterface (HookOp α) α where
  await
    | ops, .spawn, resume, fail => awaitHook ops.push ops.spawn resume fail
    | ops, .write bytes, resume, fail => awaitHook ops.push (ops.write bytes) resume fail
    | ops, .readChunk budget, resume, fail =>
        awaitHook ops.push (ops.readChunk budget) resume fail
    | ops, .closeStdin, resume, fail => awaitHook ops.push ops.closeStdin resume fail
    | ops, .terminate, resume, fail => awaitHook ops.push ops.terminate resume fail

/-- Lifecycle of one submission in the driver-side completion registry. -/
inductive SubmissionState where
  /-- The command is in flight and still owes its completion. -/
  | awaiting
  /-- The command has reached its terminal response; a duplicate terminator for the
  same id is stale. -/
  | finished
  deriving BEq, Inhabited

/-- One entry of the driver-side completion registry: the command name submitted under
a correlation id and whether it still awaits its terminal response. -/
structure SubmissionRecord where
  /-- The wire command name submitted under the correlation id. -/
  command : String
  /-- Whether the command is still awaiting its response. -/
  status : SubmissionState := .awaiting
  deriving BEq, Inhabited

/-- A typed queued observation produced while submitting commands or stepping incoming
frames. -/
inductive SessionEvent where
  /-- One command completed successfully, exactly once per correlation id. -/
  | completed (id : String) (command : String) (response : Frame)
  /-- One command failed: the correlation id, the command name it was submitted under,
  and the failure detail carried by the response. -/
  | failed (command : String) (id : String) (error : Option String) (code : Option String)
  /-- A success response whose decoded data does not bind to the submitted command's
  declared payload family: the correlation id, the submitted command name, and the parse
  refusal detail. -/
  | completionRefused (id : String) (command : String) (detail : String)
  /-- A duplicate or late terminator for an id already finished; no second completion is
  emitted. -/
  | staleCompletion (id : String) (command : String) (frame : Frame)
  /-- A frame that correlates to no known submission or command. -/
  | uncorrelatedFrame (frame : Frame)
  /-- An accepted prompt's terminal completion, carried from the engine. -/
  | promptCompleted (id : String) (completion : PromptCompletion)
  /-- A failed prompt response: the prompt was not accepted and owes no completion. -/
  | promptNotAccepted (id : String) (error : Option String) (code : Option String)
  /-- The session yielded control. -/
  | yielded
  /-- The session settled. -/
  | settled
  /-- A streamed message was delivered. -/
  | messageDelivered (messageId : Option String) (message : AgentMessage)
  /-- A streamed message's end frame differed from its in-flight assembly beyond the
  end-only completion metadata. -/
  | messageMismatch (messageId : Option String) (assembled : AssistantMessage)
  /-- A streamed message update's raw typed event keyed by optional `messageId`. -/
  | messageDelta (messageId : Option String) (event : AssistantMessageEvent)
  /-- A tier-3 protocol event passed through from the engine: the typed event kind and
  the raw frame JSON exactly as `Frame.unknown_frame` carries it, the whole frame object
  including its `type` member, lossless. -/
  | tier3Event (kind : Tier3EventKind) (payload : Lean.Json)
  deriving BEq, Inhabited

/-- A typed refusal from the session driver surface. -/
inductive SessionError where
  /-- Teardown was requested while a settlement stretch is still open. -/
  | teardownWithOpenStretch
  /-- A submission arrived after teardown completed. -/
  | submissionAfterTeardown
  /-- A teardown attempt arrived after teardown already completed. -/
  | teardownAfterTeardown
  /-- The spawn hook failed to spawn the frame source. -/
  | spawnFailed (detail : String)
  /-- The write hook failed to write a frame. -/
  | writeFailed (detail : String)
  /-- The read hook failed. -/
  | readFailed (detail : String)
  /-- A drain read armed with the shutdown deadline reported `timedOut`. -/
  | shutdownDeadlineExpired
  /-- The engine refused a frame or a request. -/
  | engineFailed (error : EngineError)
  /-- The freshly spawned frame source's `open_session` completion did not report the
  requested session id: the bind failed, was refused, or decoded to a different
  session id. -/
  | attachSessionUnknown (sessionId : String)
  /-- The raw machine-level failure carrier for an `IO.Error` entering the raise
  channel through `IntoRaise`. -/
  | hookFailed (detail : String)
  /-- An await found no matching queued event on a torn-down state. -/
  | awaitAfterTeardown
  /-- The stream reached end of file before a matching event arrived. -/
  | awaitEndOfStream
  /-- No submission is registered under the awaited correlation id. -/
  | completionUnknown (id : String)
  /-- The awaited correlation id already reached its terminal response and its
  completion event is no longer queued. -/
  | completionAlreadyFinished (id : String)
  /-- The awaited prompt id is not an active stretch opener. -/
  | promptNotActive (id : String)
  /-- The awaited prompt was not accepted: the id, failure detail, and optional code
  carried by its `promptNotAccepted` event. -/
  | promptRejected (id : String) (error : Option String) (code : Option String)
  deriving BEq, Repr, Inhabited

/-- Map every raw `IO.Error` entering a session machine's raise channel exactly once to
`SessionError.hookFailed`, keeping the failure message. -/
instance : LeanIn.Runtime.IntoRaise SessionError where
  ofIOError e := .hookFailed (toString e)

/-- Render a session raise leaving an IO boundary uncaught to an `IO.Error`, naming its
constructor in the message. -/
instance : LeanIn.Runtime.OutOfRaise SessionError where
  toIOError error :=
    match error with
    | .teardownWithOpenStretch =>
        IO.userError "SessionError.teardownWithOpenStretch"
    | .submissionAfterTeardown =>
        IO.userError "SessionError.submissionAfterTeardown"
    | .teardownAfterTeardown =>
        IO.userError "SessionError.teardownAfterTeardown"
    | .spawnFailed detail =>
        IO.userError s!"SessionError.spawnFailed {detail}"
    | .writeFailed detail =>
        IO.userError s!"SessionError.writeFailed {detail}"
    | .readFailed detail =>
        IO.userError s!"SessionError.readFailed {detail}"
    | .shutdownDeadlineExpired =>
        IO.userError "SessionError.shutdownDeadlineExpired"
    | .engineFailed error =>
        IO.userError s!"SessionError.engineFailed {reprStr error}"
    | .attachSessionUnknown sessionId =>
        IO.userError s!"SessionError.attachSessionUnknown {sessionId}"
    | .hookFailed detail =>
        IO.userError s!"SessionError.hookFailed {detail}"
    | .awaitAfterTeardown =>
        IO.userError "SessionError.awaitAfterTeardown"
    | .awaitEndOfStream =>
        IO.userError "SessionError.awaitEndOfStream"
    | .completionUnknown id =>
        IO.userError s!"SessionError.completionUnknown {id}"
    | .completionAlreadyFinished id =>
        IO.userError s!"SessionError.completionAlreadyFinished {id}"
    | .promptNotActive id =>
        IO.userError s!"SessionError.promptNotActive {id}"
    | .promptRejected id error code =>
        IO.userError
          s!"SessionError.promptRejected {id} error={reprStr error} code={reprStr code}"

/-- One caller-facing tier-1 command request. Every constructor renders to its public
`Frame` constructor with an engine-assigned correlation id. `negotiate_protocol` is
excluded: the handshake owns it as an engine reply. -/
inductive SessionRequest where
  /-- Submit a prompt (`prompt`). -/
  | prompt (params : PromptParams)
  /-- Steer the running agent (`steer`). -/
  | steer (params : SteerParams)
  /-- Queue a follow-up (`follow_up`). -/
  | follow_up (params : FollowUpParams)
  /-- Remove a queued message (`remove_queued_message`). -/
  | remove_queued_message (params : RemoveQueuedMessageParams)
  /-- Promote a queued message (`promote_queued_message`). -/
  | promote_queued_message (params : PromoteQueuedMessageParams)
  /-- Abort the running work (`abort`). -/
  | abort
  /-- Abort and submit a new prompt (`abort_and_prompt`). -/
  | abort_and_prompt (params : AbortAndPromptParams)
  /-- Abort and restore the queue (`abort_and_restore_queue`). -/
  | abort_and_restore_queue
  /-- Abort and deliver the queue (`abort_and_deliver_queue`). -/
  | abort_and_deliver_queue
  /-- Resume the session (`resume`). -/
  | resume
  /-- Run a shell command (`bash`). -/
  | bash (params : BashParams)
  /-- Cancel the running bash command (`abort_bash`). -/
  | abort_bash
  /-- Read the session state (`get_state`). -/
  | get_state
  /-- Toggle fast mode (`set_fast_mode`). -/
  | set_fast_mode (params : SetFastModeParams)
  /-- Toggle slow mode (`set_slow_mode`). -/
  | set_slow_mode (params : SetSlowModeParams)
  /-- Set the steering queue mode (`set_steering_mode`). -/
  | set_steering_mode (params : SetSteeringModeParams)
  /-- Set the follow-up queue mode (`set_follow_up_mode`). -/
  | set_follow_up_mode (params : SetFollowUpModeParams)
  /-- Set the interrupt mode (`set_interrupt_mode`). -/
  | set_interrupt_mode (params : SetInterruptModeParams)
  /-- Toggle auto compaction (`set_auto_compaction`). -/
  | set_auto_compaction (params : SetAutoCompactionParams)
  /-- Set the cache warming mode (`set_cache_warming`). -/
  | set_cache_warming (params : SetCacheWarmingParams)
  /-- Toggle auto retry (`set_auto_retry`). -/
  | set_auto_retry (params : SetAutoRetryParams)
  /-- Cancel a pending retry (`abort_retry`). -/
  | abort_retry
  /-- Set the thinking level (`set_thinking_level`). -/
  | set_thinking_level (params : SetThinkingLevelParams)
  /-- Cycle the thinking level (`cycle_thinking_level`). -/
  | cycle_thinking_level
  /-- List the available thinking levels (`get_available_thinking_levels`). -/
  | get_available_thinking_levels
  /-- Toggle the ask dialog (`set_ask_dialog`). -/
  | set_ask_dialog (params : SetAskDialogParams)
  /-- Start a new session (`new_session`). -/
  | new_session (params : NewSessionParams)
  /-- Open a session (`open_session`). -/
  | open_session (params : OpenSessionParams)
  /-- Switch to another session (`switch_session`). -/
  | switch_session (params : SwitchSessionParams)
  /-- Clear the conversation context (`clear_context`). -/
  | clear_context
  /-- Set the session name (`set_session_name`). -/
  | set_session_name (params : SetSessionNameParams)
  /-- Query session lease ownership (`get_session_lease`). -/
  | get_session_lease (params : GetSessionLeaseParams)
  /-- List subagents (`get_subagents`). -/
  | get_subagents
  /-- Steer a subagent (`steer_subagent`). -/
  | steer_subagent (params : SteerSubagentParams)
  /-- Cancel a subagent (`cancel_subagent`). -/
  | cancel_subagent (params : CancelSubagentParams)
  /-- Read or mutate the session goal (`goal`). -/
  | goal (params : GoalParams)
  /-- Set the session todos (`set_todos`). -/
  | set_todos (params : SetTodosParams)
  /-- Set a session label (`set_label`). -/
  | set_label (params : SetLabelParams)
  /-- Set the event filter (`set_event_filter`). -/
  | set_event_filter (params : SetEventFilterParams)
  /-- Set the host tools (`set_host_tools`). -/
  | set_host_tools (params : SetHostToolsParams)
  /-- Set the host URI schemes (`set_host_uri_schemes`). -/
  | set_host_uri_schemes (params : SetHostUriSchemesParams)
  /-- Set the subagent subscription level (`set_subagent_subscription`). -/
  | set_subagent_subscription (params : SetSubagentSubscriptionParams)
  /-- Select the model (`set_model`). -/
  | set_model (params : SetModelParams)
  /-- Cycle the model (`cycle_model`). -/
  | cycle_model
  /-- List the available models (`get_available_models`). -/
  | get_available_models
  /-- Read the model picker rows (`get_model_picker`). -/
  | get_model_picker (params : GetModelPickerParams)
  /-- List the available slash commands (`get_available_commands`). -/
  | get_available_commands
  /-- Read the session statistics (`get_session_stats`). -/
  | get_session_stats
  /-- Read the session messages (`get_messages`). -/
  | get_messages
  /-- Read one page of session messages (`get_messages_page`). -/
  | get_messages_page (params : GetMessagesPageParams)
  deriving BEq, Inhabited

/-- Driver-owned line-framing state: unconsumed raw stream bytes held as a newest-first
chunk rope, the total buffered byte count, and the number of leading bytes already
scanned inside the cap without finding a newline. It is plain immutable data and is
serialized by `Session.snapshot`/`Session.restore`. -/
structure SessionFraming where
  /-- Unconsumed raw byte chunks, newest first; stream order is the reverse of this
  list. Appending a chunk is one cons, so byte-by-byte splits stay linear. -/
  chunks : List ByteArray := []
  /-- Total unconsumed byte count across `chunks`. -/
  buffered : Nat := 0
  /-- Leading bytes already scanned for a newline within the cap without finding one. -/
  scanned : Nat := 0
  deriving BEq, Inhabited

/-- The session driver's running state, a plain public data record. -/
structure SessionDriverState where
  /-- The wrapped pure engine state. -/
  engine : EngineState := EngineState.new
  /-- Unconsumed raw stream bytes awaiting line framing; empty by default. -/
  framing : SessionFraming := {}
  /-- Driver-side completion registry: correlation id to the submitted command and its
  completion lifecycle. -/
  submissions : List (String × SubmissionRecord) := []
  /-- Queued observation events in emission order. -/
  events : List SessionEvent := []
  /-- Whether a settlement stretch is currently open. -/
  stretchOpen : Bool := false
  /-- The correlation ids of stretch-opening submissions (`prompt`, `abort_and_prompt`)
  still outstanding in the current stretch: the work that can still produce settlement. -/
  stretchOpeners : List String := []
  /-- Whether teardown has completed and further submission is refused. -/
  tornDown : Bool := false
  /-- Typed recoverable decode failures observed during intake, in order. -/
  parseErrors : List WireError := []
  deriving BEq, Inhabited

/-- A fresh driver state wrapping a fresh engine state with empty framing, an empty
registry, an empty event queue, no open stretch, and no teardown recorded. -/
def SessionDriverState.new : SessionDriverState := {}

/-- What one `Session.step` observed, what replies it wants sent, and the next state. -/
structure SessionStep where
  /-- Typed events emitted by this step, in order. -/
  events : List SessionEvent
  /-- Outgoing frames the engine wants sent in response to this intake. -/
  replies : List Frame
  /-- The driver state after the intake, with the events appended to its queue. -/
  state : SessionDriverState
  deriving BEq, Inhabited

/-- One result of a caller-driven `Session.pump` intake read. -/
inductive SessionPump where
  /-- One line was decoded, stepped, and its engine replies written; the typed events
  and replies this step produced. -/
  | line (events : List SessionEvent) (replies : List Frame)
  /-- One line failed to decode; the error was appended to `parseErrors` and intake
  continues. -/
  | parseError (error : WireError)
  /-- The stream reached end of file. -/
  | eof
  deriving BEq, Inhabited

namespace Session

/-- The decoded payload of a `SessionEvent.completed` observation, when the event is a
success response carrying its decoded data. -/
def completedData? : SessionEvent → Option ResponseData
  | .completed _ _ (.response _ _ true data _ _) => some data
  | _ => none

/-- The decoded payload of a completed event whose submitted command name is one of
`commands` and whose success response frame names the same command. -/
private def completedPayloadFor? (commands : List String) (event : SessionEvent) :
    Option ResponseData :=
  match event with
  | .completed _ eventCommand (.response _ frameCommand true data _ _) =>
      if commands.contains eventCommand && frameCommand == eventCommand then
        some data
      else
        none
  | _ => none

/-- Extract one payload constructor family from a completed event whose command name is
in `commands`. -/
private def selectCompleted (commands : List String)
    (select : ResponseData → Option α) (event : SessionEvent) : Option α :=
  match completedPayloadFor? commands event with
  | some data => select data
  | none => none

/-- The `SessionState` of a `get_state` completion, binding the command name and the
`sessionState` payload family. -/
def completedSessionState? (event : SessionEvent) : Option SessionState :=
  selectCompleted ["get_state"] (fun
    | .sessionState state => some state
    | _ => none) event

/-- The `BashResult` of a `bash` completion, binding the command name and the
`bashResult` payload family. -/
def completedBashResult? (event : SessionEvent) : Option BashResult :=
  selectCompleted ["bash"] (fun
    | .bashResult result => some result
    | _ => none) event

/-- The `SubagentSnapshot` list of a `get_subagents` completion, binding the command
name and the `subagents` payload family. -/
def completedSubagents? (event : SessionEvent) : Option (List SubagentSnapshot) :=
  selectCompleted ["get_subagents"] (fun
    | .subagents subagents => some subagents
    | _ => none) event

/-- The `CancellationResult` of a `new_session`, `switch_session`, or
`cancel_subagent` completion, binding the command set and the `cancellation` payload
family. -/
def completedCancellation? (event : SessionEvent) : Option CancellationResult :=
  selectCompleted ["new_session", "switch_session", "cancel_subagent"] (fun
    | .cancellation result => some result
    | _ => none) event

/-- The `enabled` flag of a `set_slow_mode` or `set_ask_dialog` completion, binding the
command set and the `enabled` payload family. -/
def completedEnabled? (event : SessionEvent) : Option Bool :=
  selectCompleted ["set_slow_mode", "set_ask_dialog"] (fun
    | .enabled enabled => some enabled
    | _ => none) event

/-- The `RemoveQueuedMessageResult` of a `remove_queued_message` completion, binding the
command name and the `removeQueuedMessage` payload family. -/
def completedRemoveQueuedMessage? (event : SessionEvent) :
    Option RemoveQueuedMessageResult :=
  selectCompleted ["remove_queued_message"] (fun
    | .removeQueuedMessage result => some result
    | _ => none) event

/-- The `PromoteQueuedMessageResult` of a `promote_queued_message` completion, binding
the command name and the `promoteQueuedMessage` payload family. -/
def completedPromoteQueuedMessage? (event : SessionEvent) :
    Option PromoteQueuedMessageResult :=
  selectCompleted ["promote_queued_message"] (fun
    | .promoteQueuedMessage result => some result
    | _ => none) event

/-- The `AbortAndRestoreQueueResult` of an `abort_and_restore_queue` completion, binding
the command name and the `abortAndRestoreQueue` payload family. -/
def completedAbortAndRestoreQueue? (event : SessionEvent) :
    Option AbortAndRestoreQueueResult :=
  selectCompleted ["abort_and_restore_queue"] (fun
    | .abortAndRestoreQueue result => some result
    | _ => none) event

/-- The aborted flag of an `abort_and_deliver_queue` completion, binding the command
name and the `abortAndDeliverQueue` payload family. -/
def completedAbortAndDeliverQueue? (event : SessionEvent) : Option Bool :=
  selectCompleted ["abort_and_deliver_queue"] (fun
    | .abortAndDeliverQueue aborted => some aborted
    | _ => none) event

/-- The dropped count of a `clear_context` completion, binding the command name and the
`clearContext` payload family. -/
def completedClearContext? (event : SessionEvent) : Option Float :=
  selectCompleted ["clear_context"] (fun
    | .clearContext droppedCount => some droppedCount
    | _ => none) event

/-- The `OpenSessionResult` of an `open_session` completion, binding the command name
and the `openSession` payload family. -/
def completedOpenSession? (event : SessionEvent) : Option OpenSessionResult :=
  selectCompleted ["open_session"] (fun
    | .openSession result => some result
    | _ => none) event

/-- The `FastModeResult` of a `set_fast_mode` completion, binding the command name and
the `fastMode` payload family. -/
def completedFastMode? (event : SessionEvent) : Option FastModeResult :=
  selectCompleted ["set_fast_mode"] (fun
    | .fastMode result => some result
    | _ => none) event

/-- The optional `ThinkingLevelCycleResult` of a `cycle_thinking_level` completion,
binding the command name and the `thinkingLevelCycle` payload family. -/
def completedThinkingLevelCycle? (event : SessionEvent) :
    Option (Option ThinkingLevelCycleResult) :=
  selectCompleted ["cycle_thinking_level"] (fun
    | .thinkingLevelCycle result => some result
    | _ => none) event

/-- The available thinking levels of a `get_available_thinking_levels` completion,
binding the command name and the `availableThinkingLevels` payload family. -/
def completedAvailableThinkingLevels? (event : SessionEvent) :
    Option (List ThinkingLevel) :=
  selectCompleted ["get_available_thinking_levels"] (fun
    | .availableThinkingLevels levels => some levels
    | _ => none) event

/-- The `CacheWarmingMode` of a `set_cache_warming` completion, binding the command
name and the `cacheWarmingMode` payload family. -/
def completedCacheWarmingMode? (event : SessionEvent) : Option CacheWarmingMode :=
  selectCompleted ["set_cache_warming"] (fun
    | .cacheWarmingMode mode => some mode
    | _ => none) event

/-- The held and unknown lease ids of a `get_session_lease` completion, binding the
command name and the `sessionLease` payload family. -/
def completedSessionLease? (event : SessionEvent) :
    Option (List String × List String) :=
  selectCompleted ["get_session_lease"] (fun
    | .sessionLease held unknown => some (held, unknown)
    | _ => none) event

/-- The `GoalResult` of a `goal` completion, binding the command name and the `goal`
payload family. -/
def completedGoal? (event : SessionEvent) : Option GoalResult :=
  selectCompleted ["goal"] (fun
    | .goal result => some result
    | _ => none) event

/-- The todo phases of a `set_todos` completion, binding the command name and the `todos`
payload family. -/
def completedTodos? (event : SessionEvent) : Option (List TodoPhase) :=
  selectCompleted ["set_todos"] (fun
    | .todos phases => some phases
    | _ => none) event

/-- The event filter and message-update filter of a `set_event_filter` completion,
binding the command name and the `eventFilter` payload family. -/
def completedEventFilter? (event : SessionEvent) :
    Option (Option (List String) × Option MessageUpdates) :=
  selectCompleted ["set_event_filter"] (fun
    | .eventFilter events messageUpdates => some (events, messageUpdates)
    | _ => none) event

/-- The hosted tool names of a `set_host_tools` completion, binding the command name and
the `hostTools` payload family. -/
def completedHostTools? (event : SessionEvent) : Option (List String) :=
  selectCompleted ["set_host_tools"] (fun
    | .hostTools toolNames => some toolNames
    | _ => none) event

/-- The hosted URI schemes of a `set_host_uri_schemes` completion, binding the command
name and the `uriSchemes` payload family. -/
def completedUriSchemes? (event : SessionEvent) : Option (List String) :=
  selectCompleted ["set_host_uri_schemes"] (fun
    | .uriSchemes schemes => some schemes
    | _ => none) event

/-- The subscription level of a `set_subagent_subscription` completion, binding the
command name and the `subagentSubscription` payload family. -/
def completedSubagentSubscription? (event : SessionEvent) :
    Option SubagentSubscriptionLevel :=
  selectCompleted ["set_subagent_subscription"] (fun
    | .subagentSubscription level => some level
    | _ => none) event

/-- The selected `ModelInfo` of a `set_model` completion, binding the command name and
the `model` payload family. -/
def completedModel? (event : SessionEvent) : Option ModelInfo :=
  selectCompleted ["set_model"] (fun
    | .model result => some result
    | _ => none) event

/-- The optional `ModelCycleResult` of a `cycle_model` completion, binding the command
name and the `modelCycle` payload family. -/
def completedModelCycle? (event : SessionEvent) :
    Option (Option ModelCycleResult) :=
  selectCompleted ["cycle_model"] (fun
    | .modelCycle result => some result
    | _ => none) event

/-- The available models of a `get_available_models` completion, binding the command name
and the `models` payload family. -/
def completedModels? (event : SessionEvent) : Option (List ModelInfo) :=
  selectCompleted ["get_available_models"] (fun
    | .models models => some models
    | _ => none) event

/-- The `ModelPickerResult` of a `get_model_picker` completion, binding the command name
and the `modelPicker` payload family. -/
def completedModelPicker? (event : SessionEvent) : Option ModelPickerResult :=
  selectCompleted ["get_model_picker"] (fun
    | .modelPicker result => some result
    | _ => none) event

/-- The available slash commands of a `get_available_commands` completion, binding the
command name and the `slashCommands` payload family. -/
def completedSlashCommands? (event : SessionEvent) :
    Option (List AvailableSlashCommand) :=
  selectCompleted ["get_available_commands"] (fun
    | .slashCommands commands => some commands
    | _ => none) event

/-- The `SessionStats` of a `get_session_stats` completion, binding the command name and
the `sessionStats` payload family. -/
def completedSessionStats? (event : SessionEvent) : Option SessionStats :=
  selectCompleted ["get_session_stats"] (fun
    | .sessionStats stats => some stats
    | _ => none) event

/-- The messages of a `get_messages` completion, binding the command name and the
`getMessages` payload family. -/
def completedMessages? (event : SessionEvent) : Option (List AgentMessage) :=
  selectCompleted ["get_messages"] (fun
    | .getMessages messages => some messages
    | _ => none) event

/-- The `MessagesPage` of a `get_messages_page` completion, binding the command name and
the `messagesPage` payload family. -/
def completedMessagesPage? (event : SessionEvent) : Option MessagesPage :=
  selectCompleted ["get_messages_page"] (fun
    | .messagesPage page => some page
    | _ => none) event

/-- The data-less ack of a no-data command completion, binding the event's command name
to the ack command set, the response frame's command name to it, and the payload family
to `noData`. `abort_and_prompt` stays outside the set under the prompt fence. -/
def completedAck? (event : SessionEvent) : Option Unit :=
  selectCompleted
    ["steer", "follow_up", "abort", "resume", "abort_bash", "set_steering_mode",
     "set_follow_up_mode", "set_interrupt_mode", "set_auto_compaction",
     "set_auto_retry", "abort_retry", "set_thinking_level", "set_session_name",
     "steer_subagent", "set_label"]
    (fun
      | .noData => some ()
      | _ => none) event

/-- Render one caller-facing request to its command name and public frame under `id`. -/
private def renderCommand (id : String) : SessionRequest → String × Frame
  | .prompt params => ("prompt", .prompt (some id) params)
  | .steer params => ("steer", .steer (some id) params)
  | .follow_up params => ("follow_up", .follow_up (some id) params)
  | .remove_queued_message params =>
      ("remove_queued_message", .remove_queued_message (some id) params)
  | .promote_queued_message params =>
      ("promote_queued_message", .promote_queued_message (some id) params)
  | .abort => ("abort", .abort (some id))
  | .abort_and_prompt params => ("abort_and_prompt", .abort_and_prompt (some id) params)
  | .abort_and_restore_queue =>
      ("abort_and_restore_queue", .abort_and_restore_queue (some id))
  | .abort_and_deliver_queue =>
      ("abort_and_deliver_queue", .abort_and_deliver_queue (some id))
  | .resume => ("resume", .resume (some id))
  | .bash params => ("bash", .bash (some id) params)
  | .abort_bash => ("abort_bash", .abort_bash (some id))
  | .get_state => ("get_state", .get_state (some id))
  | .set_fast_mode params => ("set_fast_mode", .set_fast_mode (some id) params)
  | .set_slow_mode params => ("set_slow_mode", .set_slow_mode (some id) params)
  | .set_steering_mode params =>
      ("set_steering_mode", .set_steering_mode (some id) params)
  | .set_follow_up_mode params =>
      ("set_follow_up_mode", .set_follow_up_mode (some id) params)
  | .set_interrupt_mode params =>
      ("set_interrupt_mode", .set_interrupt_mode (some id) params)
  | .set_auto_compaction params =>
      ("set_auto_compaction", .set_auto_compaction (some id) params)
  | .set_cache_warming params =>
      ("set_cache_warming", .set_cache_warming (some id) params)
  | .set_auto_retry params => ("set_auto_retry", .set_auto_retry (some id) params)
  | .abort_retry => ("abort_retry", .abort_retry (some id))
  | .set_thinking_level params =>
      ("set_thinking_level", .set_thinking_level (some id) params)
  | .cycle_thinking_level =>
      ("cycle_thinking_level", .cycle_thinking_level (some id))
  | .get_available_thinking_levels =>
      ("get_available_thinking_levels", .get_available_thinking_levels (some id))
  | .set_ask_dialog params => ("set_ask_dialog", .set_ask_dialog (some id) params)
  | .new_session params => ("new_session", .new_session (some id) params)
  | .open_session params => ("open_session", .open_session (some id) params)
  | .switch_session params => ("switch_session", .switch_session (some id) params)
  | .clear_context => ("clear_context", .clear_context (some id))
  | .set_session_name params =>
      ("set_session_name", .set_session_name (some id) params)
  | .get_session_lease params =>
      ("get_session_lease", .get_session_lease (some id) params)
  | .get_subagents => ("get_subagents", .get_subagents (some id))
  | .steer_subagent params => ("steer_subagent", .steer_subagent (some id) params)
  | .cancel_subagent params => ("cancel_subagent", .cancel_subagent (some id) params)
  | .goal params => ("goal", .goal (some id) params)
  | .set_todos params => ("set_todos", .set_todos (some id) params)
  | .set_label params => ("set_label", .set_label (some id) params)
  | .set_event_filter params => ("set_event_filter", .set_event_filter (some id) params)
  | .set_host_tools params => ("set_host_tools", .set_host_tools (some id) params)
  | .set_host_uri_schemes params =>
      ("set_host_uri_schemes", .set_host_uri_schemes (some id) params)
  | .set_subagent_subscription params =>
      ("set_subagent_subscription", .set_subagent_subscription (some id) params)
  | .set_model params => ("set_model", .set_model (some id) params)
  | .cycle_model => ("cycle_model", .cycle_model (some id))
  | .get_available_models =>
      ("get_available_models", .get_available_models (some id))
  | .get_model_picker params =>
      ("get_model_picker", .get_model_picker (some id) params)
  | .get_available_commands =>
      ("get_available_commands", .get_available_commands (some id))
  | .get_session_stats => ("get_session_stats", .get_session_stats (some id))
  | .get_messages => ("get_messages", .get_messages (some id))
  | .get_messages_page params =>
      ("get_messages_page", .get_messages_page (some id) params)

/-- Register a submission in the driver-side completion registry and return the
updated state. -/
private def registerSubmission (state : SessionDriverState) (id command : String) :
    SessionDriverState :=
  { state with
    submissions := state.submissions ++ [(id, { command := command })] }

/-- Open a settlement stretch if none is open, re-arming the engine's sticky settlement
observation through its public `settled` field so the new stretch's settle is observed
too, then record `id` as an outstanding stretch opener. The re-arm clears only
`settled`: a deferred `session_settled` twin arriving after it while the new opener
still awaits its terminal result is swallowed engine-side before any outcome reaches
the driver. A second opener under an already open stretch is additional settleable
work, not a re-arm: the stretch stays open, the engine's settled flag is untouched, and
the id is appended. Steering activity never calls this, so an open stretch is neither
closed nor re-armed by a steer or follow-up. -/
private def openStretch (state : SessionDriverState) (id : String) : SessionDriverState :=
  let base :=
    if state.stretchOpen then
      state
    else
      { state with
        stretchOpen := true
        engine := { state.engine with settled := false }
        stretchOpeners := [] }
  { base with stretchOpeners := base.stretchOpeners ++ [id] }

/-- Submit one tier-1 command: render its frame with an engine-assigned correlation id,
register its correlation, and return the frame and next state without waiting.

`prompt` and `bash` go through `Engine.submit` so the engine owns prompt-table and bash
capability semantics. Every other command renders locally from its public `Frame`
constructor and registers in the engine's pending-command table (plus the pending-prompt
table for `abort_and_prompt`, whose terminal `prompt_result` the engine correlates).
A state already torn down refuses submission with `SessionError.submissionAfterTeardown`. -/
def submit (state : SessionDriverState) (request : SessionRequest) :
    Except SessionError (Frame × SessionDriverState) :=
  if state.tornDown then
    .error .submissionAfterTeardown
  else
    match request with
    | .prompt params =>
        let id := toString state.engine.nextId
        match Engine.submit state.engine (.prompt params) with
        | .error error => .error (.engineFailed error)
        | .ok (frame, engine) =>
            let state' := openStretch (registerSubmission
              { state with engine := engine } id "prompt") id
            .ok (frame, state')
    | .bash params =>
        let id := toString state.engine.nextId
        match Engine.submit state.engine (.bash params) with
        | .error error => .error (.engineFailed error)
        | .ok (frame, engine) =>
            let state' := registerSubmission
              { state with engine := engine } id "bash"
            .ok (frame, state')
    | _ =>
        let id := toString state.engine.nextId
        let (command, frame) := renderCommand id request
        let pendingPrompts :=
          if command == "abort_and_prompt" then
            state.engine.pendingPrompts ++ [(id, PromptProgress.awaitingResult)]
          else
            state.engine.pendingPrompts
        let engine := { state.engine with
          nextId := state.engine.nextId + 1
          pendingCommands := state.engine.pendingCommands ++ [(id, command)]
          pendingPrompts := pendingPrompts }
        let state' := registerSubmission { state with engine := engine } id command
        let state'' :=
          if command == "abort_and_prompt" then openStretch state' id else state'
        .ok (frame, state'')

/-- Look up a submission record by correlation id. -/
private def findSubmission (id : String) (entries : List (String × SubmissionRecord)) :
    Option SubmissionRecord :=
  match entries with
  | [] => none
  | (key, record) :: rest =>
      if key == id then some record else findSubmission id rest

/-- Mark the submission under `id` finished in the registry. -/
private def markFinished (id : String) (entries : List (String × SubmissionRecord)) :
    List (String × SubmissionRecord) :=
  entries.map fun entry =>
    if entry.1 == id then (entry.1, { entry.2 with status := .finished }) else entry

/-- The command name carried by a response frame, when the frame is a response. -/
private def responseFrameCommand? : Frame → Option String
  | .response _ command _ _ _ _ => some command
  | _ => none

/-- The correlation id carried by a correlated terminator frame, when present. -/
private def terminatorId? : Frame → Option String
  | .response (some id) _ _ _ _ _ => some id
  | .prompt_result (some id) _ _ _ _ => some id
  | _ => none

/-- Constructor identity of a decoded response-data payload, used to bind a success
response's data to the family its submitted command declares. -/
private def responseDataFamily : ResponseData → String
  | .noData => "noData"
  | .raw _ => "raw"
  | .negotiateProtocol _ => "negotiateProtocol"
  | .promptAck _ => "promptAck"
  | .removeQueuedMessage _ => "removeQueuedMessage"
  | .promoteQueuedMessage _ => "promoteQueuedMessage"
  | .abortAndDeliverQueue _ => "abortAndDeliverQueue"
  | .abortAndRestoreQueue _ => "abortAndRestoreQueue"
  | .cancellation _ => "cancellation"
  | .clearContext _ => "clearContext"
  | .openSession _ => "openSession"
  | .sessionState _ => "sessionState"
  | .fastMode _ => "fastMode"
  | .enabled _ => "enabled"
  | .thinkingLevelCycle _ => "thinkingLevelCycle"
  | .availableThinkingLevels _ => "availableThinkingLevels"
  | .cacheWarmingMode _ => "cacheWarmingMode"
  | .sessionLease _ _ => "sessionLease"
  | .goal _ => "goal"
  | .todos _ => "todos"
  | .eventFilter _ _ => "eventFilter"
  | .hostTools _ => "hostTools"
  | .uriSchemes _ => "uriSchemes"
  | .subagentSubscription _ => "subagentSubscription"
  | .model _ => "model"
  | .modelCycle _ => "modelCycle"
  | .models _ => "models"
  | .modelPicker _ => "modelPicker"
  | .slashCommands _ => "slashCommands"
  | .sessionStats _ => "sessionStats"
  | .bashResult _ => "bashResult"
  | .subagents _ => "subagents"
  | .getMessages _ => "getMessages"
  | .messagesPage _ => "messagesPage"

/-- Declared response-data constructor family for a submitted command name, mirroring
`decodeResponseData` in `OmpRpc.Wire`. `none` marks commands outside the bind table and
the prompt command family, whose response handling is unchanged. -/
private def declaredResponseDataFamily? : String → Option String
  | "negotiate_protocol" => some "negotiateProtocol"
  | "remove_queued_message" => some "removeQueuedMessage"
  | "promote_queued_message" => some "promoteQueuedMessage"
  | "abort_and_restore_queue" => some "abortAndRestoreQueue"
  | "abort_and_deliver_queue" => some "abortAndDeliverQueue"
  | "bash" => some "bashResult"
  | "get_state" => some "sessionState"
  | "set_fast_mode" => some "fastMode"
  | "set_slow_mode" => some "enabled"
  | "set_cache_warming" => some "cacheWarmingMode"
  | "cycle_thinking_level" => some "thinkingLevelCycle"
  | "get_available_thinking_levels" => some "availableThinkingLevels"
  | "set_ask_dialog" => some "enabled"
  | "new_session" | "switch_session" | "cancel_subagent" => some "cancellation"
  | "open_session" => some "openSession"
  | "clear_context" => some "clearContext"
  | "get_session_lease" => some "sessionLease"
  | "get_subagents" => some "subagents"
  | "goal" => some "goal"
  | "set_todos" => some "todos"
  | "set_event_filter" => some "eventFilter"
  | "set_host_tools" => some "hostTools"
  | "set_host_uri_schemes" => some "uriSchemes"
  | "set_subagent_subscription" => some "subagentSubscription"
  | "set_model" => some "model"
  | "cycle_model" => some "modelCycle"
  | "get_available_models" => some "models"
  | "get_model_picker" => some "modelPicker"
  | "get_available_commands" => some "slashCommands"
  | "get_session_stats" => some "sessionStats"
  | "get_messages" => some "getMessages"
  | "get_messages_page" => some "messagesPage"
  -- No-data commands (`steer`, `follow_up`, `abort`, `resume`, `abort_bash`, the
  -- `set_*` ack family, and the other commands whose success response declares no
  -- `data` member), prompt commands, and commands outside the table declare no payload
  -- to bind; their success responses keep their existing completion passthrough.
  | _ => none

/-- Check that a success response's decoded data binds to the family declared by the
submitted command name. Commands outside the table accept any decoded data. -/
private def bindResponseData (command : String) (data : ResponseData) :
    Except String Unit :=
  match declaredResponseDataFamily? command with
  | none => .ok ()
  | some expected =>
      let actual := responseDataFamily data
      if actual == expected then
        .ok ()
      else
        .error s!"response data for command '{command}' does not bind to its declared \
          payload family: expected {expected}, got {actual}"

/-- Completion or typed-failure event(s) for a response frame under its command name. -/
private def responseEvents (id command : String) (response : Frame) :
    List SessionEvent :=
  match response with
  | .response _ _ true data _ _ =>
      match bindResponseData command data with
      | .ok () => [.completed id command response]
      | .error detail => [.completionRefused id command detail]
  | .response _ _ false _ error code => [.failed command id error code]
  | _ => [.completed id command response]

/-- Whether a response frame reports failure. -/
private def responseFailed : Frame → Bool
  | .response _ _ false _ _ _ => true
  | _ => false

/-- Map one engine outcome to driver events and next state, applying exactly-once
completion bookkeeping for correlated responses and stale terminators. -/
private def foldOutcome (state : SessionDriverState) (inFrame : Frame)
    (outcome : EngineOutcome) : SessionDriverState × List SessionEvent :=
  match outcome with
  | .correlatedResponse id command response =>
      match findSubmission id state.submissions with
      | some record =>
          match record.status with
          | .awaiting =>
              let state' :=
                { state with submissions := markFinished id state.submissions }
              let emitted :=
                if (record.command == "prompt"
                    || record.command == "abort_and_prompt")
                    && responseFailed response then
                  []
                else
                  responseEvents id record.command response
              (state', emitted)
          | .finished =>
              (state, [.staleCompletion id record.command response])
      | none =>
          let command := (responseFrameCommand? response).getD command
          (state, responseEvents id command response)
  | .promptCompleted id completion =>
      (state, [.promptCompleted id completion])
  | .promptNotAccepted id error code =>
      let remaining := state.stretchOpeners.filter (fun opener => opener != id)
      let state' :=
        if state.stretchOpen && remaining.isEmpty then
          { state with stretchOpen := false, stretchOpeners := remaining }
        else
          { state with stretchOpeners := remaining }
      (state', [.promptNotAccepted id error code])
  | .stalePromptCompletion id _completion =>
      let command :=
        match findSubmission id state.submissions with
        | some record => record.command
        | none => "prompt"
      (state, [.staleCompletion id command inFrame])
  | .uncorrelatedFrame frame =>
      match terminatorId? frame with
      | some id =>
          match findSubmission id state.submissions with
          | some record => (state, [.staleCompletion id record.command frame])
          | none => (state, [.uncorrelatedFrame frame])
      | none => (state, [.uncorrelatedFrame frame])
  | .yielded => (state, [.yielded])
  | .settled =>
      let state' :=
        if state.stretchOpen then
          { state with stretchOpen := false, stretchOpeners := [] }
        else
          state
      (state', [.settled])
  | .messageDelivered messageId message =>
      (state, [.messageDelivered messageId message])
  | .messageMismatch messageId assembled =>
      (state, [.messageMismatch messageId assembled])
  | .messageDelta messageId event =>
      (state, [.messageDelta messageId event])
  | .tier3Event kind payload =>
      (state, [.tier3Event kind payload])

/-- Feed one decoded incoming frame through the engine and append the resulting typed
events to the state's observation queue, returning this step's events, engine replies,
and next state.

A per-command response correlates to its submission record and emits exactly one
completion or typed failure event; a duplicate terminator for a finished id surfaces as
a stale-completion event; an uncorrelated frame passes through as an observation; yield,
settled, message, and tier-3 envelope outcomes pass through as typed events. An engine
refusal surfaces as `SessionError.engineFailed`. -/
def step (state : SessionDriverState) (frame : Frame) :
    Except SessionError SessionStep :=
  match Engine.step state.engine frame with
  | .error error => .error (.engineFailed error)
  | .ok engineStep =>
      let (state', events) :=
        engineStep.outcomes.foldl
          (fun acc outcome =>
            let (next, emitted) := foldOutcome acc.1 frame outcome
            (next, acc.2 ++ emitted))
          (state, [])
      let nextState := { state' with
        engine := engineStep.state
        events := state'.events ++ events }
      .ok { events := events, replies := engineStep.replies, state := nextState }

private def unarmedTimeoutDetail : String :=
  "read hook returned timedOut for an unarmed read"

private def capFailureDetail (buffered : Nat) : String :=
  s!"line exceeded the read cap of {defaultMaxFrameBytes} bytes at buffered size \
    {buffered} without a newline"

private def concatChunks (chunks : List ByteArray) : ByteArray :=
  ByteArray.mk ((chunks.toArray.map (fun chunk => chunk.data)).flatten)

private partial def findNewlineFrom (bytes : ByteArray) (i stop : Nat) : Option Nat :=
  if i >= stop || i >= bytes.size then
    none
  else if bytes.get! i == 0x0A then
    some i
  else
    findNewlineFrom bytes (i + 1) stop

/-- Find the first `\n` in stream-order `chunks` at an absolute byte index in
`[startByte, limit)`. -/
private partial def findNewlineInChunks (chunks : List ByteArray)
    (base startByte limit : Nat) : Option Nat :=
  if base >= limit then
    none
  else
    match chunks with
    | [] => none
    | chunk :: rest =>
        let chunkEnd := base + chunk.size
        if chunkEnd <= startByte then
          findNewlineInChunks rest chunkEnd startByte limit
        else
          let localStart := if startByte <= base then 0 else startByte - base
          let stop := min chunk.size (limit - base)
          match findNewlineFrom chunk localStart stop with
          | some index => some (base + index)
          | none => findNewlineInChunks rest chunkEnd startByte limit

/-- Split stream-order chunks at the newline index: the bytes before the newline (the
candidate line) and the chunks after it (the retained suffix). -/
private partial def splitAtNewline (chunks : List ByteArray) (index : Nat)
    (prefixRev : List ByteArray) : ByteArray × List ByteArray :=
  match chunks with
  | [] => (concatChunks prefixRev.reverse, [])
  | chunk :: rest =>
      if index < chunk.size then
        let before := chunk.extract 0 index
        let suffix := chunk.extract (index + 1) chunk.size
        let lineChunks :=
          prefixRev.reverse ++ (if before.isEmpty then [] else [before])
        let suffixChunks := (if suffix.isEmpty then [] else [suffix]) ++ rest
        (concatChunks lineChunks, suffixChunks)
      else
        splitAtNewline rest (index - chunk.size) (chunk :: prefixRev)

private def framingFromSuffix (suffixChunks : List ByteArray) (suffixSize : Nat) :
    SessionFraming :=
  { chunks := suffixChunks.reverse, buffered := suffixSize, scanned := 0 }

/-- Consume the framed line through the newline at absolute index `index`: strip the
`\n` and at most one immediately preceding `\r`, and retain the suffix. -/
private def consumeFramedLine (state : SessionDriverState) (index : Nat) :
    ByteArray × SessionDriverState :=
  let framing := state.framing
  let chronological := framing.chunks.reverse
  let (rawLine, suffixChunks) := splitAtNewline chronological index []
  let line :=
    if rawLine.size > 0 && rawLine.get! (rawLine.size - 1) == 0x0D then
      rawLine.extract 0 (rawLine.size - 1)
    else
      rawLine
  let nextFraming := framingFromSuffix suffixChunks (framing.buffered - (index + 1))
  (line, { state with framing := nextFraming })

/-- Take the whole buffered remainder byte-for-byte as the final line at end of stream
and clear the framing buffer. -/
private def takeRemainderLine (state : SessionDriverState) :
    ByteArray × SessionDriverState :=
  let bytes := concatChunks state.framing.chunks.reverse
  (bytes, { state with framing := {} })

/-- One line-framing outcome: a framed line's bytes, end of stream, or an expired armed
deadline. -/
private inductive FrameRead where
  | line (bytes : ByteArray)
  | eof
  | timedOut

/-- Frame the next line from the state's unconsumed raw-byte buffer, reading raw chunks
through the hook only when no complete line is buffered. Buffered complete lines are
always consumed before another hook read. -/
private async def frameNext (ops : HookInterface) (budget : Option Nat)
    (state : SessionDriverState) : FrameRead × SessionDriverState raises SessionError := do
  let cap := defaultMaxFrameBytes
  let framing := state.framing
  let scanLimit := min framing.buffered cap
  let pendingLine : Option Nat :=
    if framing.scanned < scanLimit then
      findNewlineInChunks framing.chunks.reverse 0 framing.scanned scanLimit
    else
      none
  match pendingLine with
  | some index =>
      let consumed := consumeFramedLine state index
      return (.line consumed.1, consumed.2)
  | none =>
      let framing :=
        if framing.scanned < scanLimit then
          { framing with scanned := scanLimit }
        else
          framing
      let state := { state with framing := framing }
      if framing.buffered >= cap then
        throw (.readFailed (capFailureDetail framing.buffered))
      else
        let r : Except String SessionRead :=
          await (LeanIn.Async.Machine.awaitOp ops (HookOp.readChunk budget))
        match r with
        | .error detail => throw (.readFailed detail)
        | .ok .eof =>
            if state.framing.buffered == 0 then
              return (.eof, state)
            else
              let remainder := takeRemainderLine state
              return (.line remainder.1, remainder.2)
        | .ok .timedOut =>
            match budget with
            | some _ => return (.timedOut, state)
            | none => throw (.readFailed unarmedTimeoutDetail)
        | .ok (.chunk bytes) =>
            if bytes.isEmpty then
              let state := { state with framing := state.framing }
              recurse
            else
              let oldSize := state.framing.buffered
              let localStop := min bytes.size (cap - oldSize)
              match findNewlineFrom bytes 0 localStop with
              | some index =>
                  let oldChunks := state.framing.chunks.reverse
                  let headPart := bytes.extract 0 index
                  let lineChunks :=
                    oldChunks ++ (if headPart.isEmpty then [] else [headPart])
                  let rawLine := concatChunks lineChunks
                  let line :=
                    if rawLine.size > 0 && rawLine.get! (rawLine.size - 1) == 0x0D then
                      rawLine.extract 0 (rawLine.size - 1)
                    else
                      rawLine
                  let suffix := bytes.extract (index + 1) bytes.size
                  let nextFraming : SessionFraming :=
                    { chunks := if suffix.isEmpty then [] else [suffix]
                      buffered := suffix.size
                      scanned := 0 }
                  return (.line line, { state with framing := nextFraming })
              | none =>
                  let appended : SessionFraming :=
                    { chunks := bytes :: state.framing.chunks
                      buffered := oldSize + bytes.size
                      scanned := oldSize + localStop }
                  let state := { state with framing := appended }
                  if appended.buffered >= cap then
                    throw (.readFailed (capFailureDetail appended.buffered))
                  else
                    recurse

/-- Write encoded frames one at a time, one complete JSONL line including its trailing
newline per hook write, stopping at the first failure by raising
`SessionError.writeFailed`. -/
private async def writeFrames (ops : HookInterface) (frames : List Frame) :
    Unit raises SessionError := do
  match frames with
  | [] => return ()
  | frame :: rest =>
      let result : Except String Unit :=
        await (LeanIn.Async.Machine.awaitOp ops
          (HookOp.write (String.toUTF8 (encodeFrame frame ++ "\n"))))
      match result with
      | .error detail => throw (.writeFailed detail)
      | .ok () =>
          let frames := rest
          recurse

/-- One shared intake outcome: one framed line decoded, stepped, and its engine replies
written; a recoverable decode failure; end of stream; or an armed timeout. -/
private inductive IntakeOutcome where
  | line (events : List SessionEvent) (replies : List Frame)
  | parseError (error : WireError)
  | eof
  | timedOut

/-- Shared framing + decode + engine step + immediate reply-write intake used by every
Session read loop. -/
private async def intakeOnce (ops : HookInterface) (budget : Option Nat)
    (state : SessionDriverState) : IntakeOutcome × SessionDriverState raises SessionError := do
  let framed : FrameRead × SessionDriverState :=
    await (frameNext.run ops budget state)
  let state := framed.2
  match framed.1 with
  | .eof => return (.eof, state)
  | .timedOut => return (.timedOut, state)
  | .line bytes =>
      match decodeFrame state.engine.maxFrameBytes bytes with
      | .error error =>
          return (.parseError error,
            { state with parseErrors := state.parseErrors ++ [error] })
      | .ok frame =>
          match Session.step state frame with
          | .error error => throw error
          | .ok stepped =>
              let _written : Unit :=
                await (writeFrames.run ops stepped.replies)
              return (.line stepped.events stepped.replies, stepped.state)

/-- Walk the ready/negotiate handshake one unarmed framed intake at a time until the
engine has negotiated and the negotiate reply is correlated (no pending command left);
each engine reply is written immediately. -/
private async def handshakeLoop (ops : HookInterface) (state : SessionDriverState) :
    SessionDriverState raises SessionError := do
  if state.engine.negotiated && state.engine.pendingCommands.isEmpty then
    return state
  else
    let outcome : IntakeOutcome × SessionDriverState :=
      await (intakeOnce.run ops none state)
    match outcome.1 with
    | .eof =>
        throw (.readFailed "end of stream before handshake completed")
    | .timedOut => throw (.readFailed unarmedTimeoutDetail)
    | .parseError _ =>
        let state := outcome.2
        recurse
    | .line _ _ =>
        let state := outcome.2
        recurse

/-- Spawn the frame source and walk the ready/negotiate handshake once over the
injected hooks. A spawn failure raises `SessionError.spawnFailed` without running any
other hook; hook failures raise `writeFailed`/`readFailed`; engine refusals raise
`engineFailed`. Recoverable decode failures accumulate in `parseErrors` while the
handshake continues. -/
async def handshake (ops : HookInterface) : SessionDriverState raises SessionError := do
  let spawned : Except String Unit :=
    await (LeanIn.Async.Machine.awaitOp ops (HookOp.spawn))
  match spawned with
  | .error detail => throw (.spawnFailed detail)
  | .ok () =>
      let state : SessionDriverState :=
        await (handshakeLoop.run ops SessionDriverState.new)
      return state

/-- Submit one caller command non-blockingly over the hooks: render and register it
through `Session.submit`, write its encoded JSONL line including the trailing newline,
and return immediately without reading a response. -/
async def send (ops : HookInterface) (state : SessionDriverState)
    (request : SessionRequest) : SessionDriverState raises SessionError := do
  match submit state request with
  | .error error => throw error
  | .ok (frame, next) =>
      let result : Except String Unit :=
        await (LeanIn.Async.Machine.awaitOp ops
          (HookOp.write (String.toUTF8 (encodeFrame frame ++ "\n"))))
      match result with
      | .error detail => throw (.writeFailed detail)
      | .ok () => return next

/-- Admit one incoming framed line over the hooks: consume a buffered complete line
first, otherwise read raw chunks under the driver's framing state, decode the framed
line under the state's advertised frame limit, and step it through `Session.step` with
every engine reply written immediately. A single-line decode failure is recoverable and
accumulates in `parseErrors`; an engine refusal raises `SessionError.engineFailed`; EOF
returns `.eof` with the state's framing unchanged so the caller decides whether the loop
ends. -/
async def pump (ops : HookInterface) (state : SessionDriverState) :
    (SessionPump × SessionDriverState) raises SessionError := do
  let outcome : IntakeOutcome × SessionDriverState :=
    await (intakeOnce.run ops none state)
  match outcome.1 with
  | .eof => return (.eof, outcome.2)
  | .timedOut => throw (.readFailed unarmedTimeoutDetail)
  | .parseError error =>
      return (.parseError error, outcome.2)
  | .line events replies =>
      return (.line events replies, outcome.2)

/-! ## Event wait combinators -/

/-- Whether `event` is a terminal completion for correlation `id`: a completed, failed,
or refused completion, a prompt's terminal completion, or a prompt rejection. A
duplicate or stale terminator never matches. -/
private def completionMatches (id : String) : SessionEvent → Bool
  | .completed eventId _ _ => eventId == id
  | .failed _ eventId _ _ => eventId == id
  | .completionRefused eventId _ _ => eventId == id
  | .promptCompleted eventId _ => eventId == id
  | .promptNotAccepted eventId _ _ => eventId == id
  | _ => false

/-- Remove the first event satisfying `predicate`, preserving every other queued event in
its original order. -/
private def takeFirstMatch (predicate : SessionEvent → Bool) :
    List SessionEvent → Option (SessionEvent × List SessionEvent)
  | [] => none
  | event :: rest =>
      if predicate event then
        some (event, rest)
      else
        match takeFirstMatch predicate rest with
        | some (matched, remaining) => some (matched, event :: remaining)
        | none => none

/-- Whether `event` satisfies a prompt-settlement wait for `id`: any settlement, or the
target prompt's own rejection. -/
private def promptSettlementMatches (id : String) : SessionEvent → Bool
  | .settled => true
  | .promptNotAccepted eventId _ _ => eventId == id
  | _ => false

/-- Whether the engine still owes the terminal prompt completion for `id`: the prompt is
in the pending-prompt table awaiting its result, even if its response already finished
the submission record. -/
private def promptStillAwaitingResult (id : String) (state : SessionDriverState) : Bool :=
  state.engine.pendingPrompts.any fun entry =>
    entry.1 == id && entry.2 == PromptProgress.awaitingResult

/-- Await the next queued event satisfying `predicate`, pumping incoming lines until one
is observed.

The wait inspects the state's queued events in emission order and returns the first
matching event with the next state, removing only that event; every other queued event
stays in its original order. When no queued event matches, one line is pumped through
`Session.pump` (decoded, stepped, engine replies written immediately) and the wait
repeats, so each matching observation is consumed exactly once. A torn-down state with no
queued match raises `SessionError.awaitAfterTeardown` without reading a hook; end of
stream raises `SessionError.awaitEndOfStream` rather than re-reading. -/
async def awaitEvent (ops : HookInterface) (state : SessionDriverState)
    (predicate : SessionEvent → Bool) :
    SessionEvent × SessionDriverState raises SessionError := do
  match takeFirstMatch predicate state.events with
  | some (event, remaining) =>
      return (event, { state with events := remaining })
  | none =>
      if state.tornDown then
        throw (.awaitAfterTeardown)
      else
        let pumped : SessionPump × SessionDriverState :=
          await (pump.run ops state)
        match pumped.1 with
        | .eof => throw (.awaitEndOfStream)
        | .parseError _ =>
            let state := pumped.2
            recurse
        | .line _ _ =>
            let state := pumped.2
            recurse

/-- Await the terminal completion for correlation `id`, pumping incoming lines until it is
observed.

A matching event is the `completed`, `failed`, `completionRefused`, `promptCompleted`,
or `promptNotAccepted` event carrying `id`; a `staleCompletion` for the id never
satisfies the wait. It returns the first ID-matched completion or terminal outcome in
the queue and does not promise that the prompt's stretch has settled. The queued events
are checked first, so a completion already observed is returned once even when the
submission registry already marks the id finished, and only that event is removed. An
unknown id raises `SessionError.completionUnknown`, and an id whose terminal event is no
longer queued after finishing raises `SessionError.completionAlreadyFinished` instead
of waiting for a completion that cannot arrive; a prompt whose response finished the
submission record but whose pending-prompt entry still awaits its result keeps waiting
for its `.promptCompleted`. Teardown and end-of-stream refusals match
`Session.awaitEvent`. -/
async def awaitCompletion (ops : HookInterface) (state : SessionDriverState)
    (id : String) : SessionEvent × SessionDriverState raises SessionError := do
  match findSubmission id state.submissions with
  | none => throw (.completionUnknown id)
  | some record =>
      if record.status == .finished
          && !state.events.any (completionMatches id)
          && !promptStillAwaitingResult id state then
        throw (.completionAlreadyFinished id)
      else
        let awaited : SessionEvent × SessionDriverState :=
          await (awaitEvent.run ops state (completionMatches id))
        return awaited

/-- Await settlement of the active prompt `id`, pumping incoming lines until a settlement
closes its stretch.

The prompt must be an active stretch opener when the wait begins (`stretchOpen` and `id`
in `stretchOpeners`); otherwise the wait raises `SessionError.promptNotActive` without
reading a hook. Events queued at invocation are held out of the wait and restored in
place, so only a `.settled` emitted after the wait began can satisfy it: a buffered
`.settled` from an earlier stretch stays queued and is never mistaken for this prompt's
settlement. Among the later events the wait returns the first `.settled` and removes only
that event, leaving every other queued event in its original order; the returned state's
stretch bookkeeping reflects the closure of the stretch and its openers. A newly emitted
`promptNotAccepted` carrying `id` is a terminal refusal, not settlement, and raises
`SessionError.promptRejected` with the failure detail. A torn-down state with no new
settlement raises `SessionError.awaitAfterTeardown` without a hook read, and end of
stream raises `SessionError.awaitEndOfStream`. -/
async def awaitPromptSettlement (ops : HookInterface) (state : SessionDriverState)
    (id : String) : SessionEvent × SessionDriverState raises SessionError := do
  if !(state.stretchOpen && state.stretchOpeners.contains id) then
    throw (.promptNotActive id)
  else
    let waited : SessionEvent × SessionDriverState :=
      await (awaitEvent.run ops { state with events := [] }
        (promptSettlementMatches id))
    match waited.1 with
    | .promptNotAccepted _ error code =>
        throw (.promptRejected id error code)
    | event =>
        return (event, { waited.2 with events := state.events ++ waited.2.events })

/-- Drain the stream with each read armed with `budget`: EOF completes the drain,
`timedOut` raises `SessionError.shutdownDeadlineExpired`, and lines are decoded,
stepped, and answered like intake (recoverable decode failures accumulate; engine
questions raise typed). -/
private async def drainToEof (ops : HookInterface) (budget : Nat)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  let outcome : IntakeOutcome × SessionDriverState :=
    await (intakeOnce.run ops (some budget) state)
  match outcome.1 with
  | .eof => return outcome.2
  | .timedOut => throw (.shutdownDeadlineExpired)
  | .parseError _ =>
      let state := outcome.2
      recurse
  | .line _ _ =>
      let state := outcome.2
      recurse

/-- Tear down the frame source once the final settlement stretch has closed.

Precondition-guarded: a state already torn down raises
`SessionError.teardownAfterTeardown`, and a state with an open settlement stretch
raises `SessionError.teardownWithOpenStretch`; both refusals run no hook and return no
next state, leaving the caller's state unchanged.

On the normal path, close the write side, drain the remaining lines to EOF with each
read armed with `budget` (decoded under the advertised frame limit, stepped through
`Session.step`, engine replies written immediately, recoverable decode failures
accumulated, in-flight submissions completed as their lines arrive), then tear down the
frame source exactly once and mark the returned state torn down so further submission
is refused typed. A fatal drain outcome raises typed and still tears down the frame
source exactly once; `tornDown` is set only on the success path. -/
async def teardown (ops : HookInterface) (budget : Nat)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  if state.tornDown then
    throw (.teardownAfterTeardown)
  else
    if state.stretchOpen then
      throw (.teardownWithOpenStretch)
    else
      let _closed : Unit :=
        await (LeanIn.Async.Machine.awaitOp ops (HookOp.closeStdin))
      try
        let drained : SessionDriverState :=
          await (drainToEof.run ops budget state)
        let _terminated : Unit :=
          await (LeanIn.Async.Machine.awaitOp ops (HookOp.terminate))
        return { drained with tornDown := true }
      catch caught =>
        let _reaped : Unit :=
          await (LeanIn.Async.Machine.awaitOp ops (HookOp.terminate))
        throw caught

/-- Whether the submission under `id` has reached its terminal response in the
driver-side completion registry. -/
private def submissionFinished (id : String) (state : SessionDriverState) : Bool :=
  match findSubmission id state.submissions with
  | some record => record.status == .finished
  | none => false

/-- Whether the state's queued events carry a verified `open_session` completion under
`bindId` whose decoded payload reports the requested `sessionId`. -/
private def bindVerified (bindId sessionId : String) (events : List SessionEvent) : Bool :=
  events.any fun event =>
    match event with
    | .completed id _ _ =>
        id == bindId &&
          match completedOpenSession? event with
          | some result => result.sessionId == sessionId
          | none => false
    | _ => false

/-- Read unarmed framed intakes one at a time until the freshly spawned frame source's
`ready` frame renegotiates the protocol on the rehydrated state, decoding, stepping,
and writing engine replies like intake. Recoverable decode failures accumulate in
`parseErrors`; read failures, EOF, and engine refusals raise typed. -/
private async def attachNegotiateLoop (ops : HookInterface) (state : SessionDriverState) :
    SessionDriverState raises SessionError := do
  if state.engine.negotiated then
    return state
  else
    let outcome : IntakeOutcome × SessionDriverState :=
      await (intakeOnce.run ops none state)
    match outcome.1 with
    | .eof =>
        throw (.readFailed "end of stream before attach negotiation completed")
    | .timedOut => throw (.readFailed unarmedTimeoutDetail)
    | .parseError _ =>
        let state := outcome.2
        recurse
    | .line _ _ =>
        let state := outcome.2
        recurse

/-- Read unarmed framed intakes one at a time until the bind submission under `bindId`
is finished in the driver-side completion registry, decoding, stepping, and writing
engine replies like intake. Recoverable decode failures accumulate in `parseErrors`;
read failures, EOF, and engine refusals raise typed. -/
private async def attachBindLoop (ops : HookInterface) (bindId : String)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  if submissionFinished bindId state then
    return state
  else
    let outcome : IntakeOutcome × SessionDriverState :=
      await (intakeOnce.run ops none state)
    match outcome.1 with
    | .eof =>
        throw (.readFailed "end of stream before attach bind completed")
    | .timedOut => throw (.readFailed unarmedTimeoutDetail)
    | .parseError _ =>
        let state := outcome.2
        recurse
    | .line _ _ =>
        let state := outcome.2
        recurse

/-- Attach a rehydrated driver state to a freshly spawned frame source bound to
`sessionId`.

A state already torn down raises `SessionError.submissionAfterTeardown` before any
hook runs, including the spawn: the guard is attach's precondition on the rehydrated
state, while the constructor is the submission path's own refusal.

Otherwise the frame source is spawned first; a spawn failure raises
`SessionError.spawnFailed` without running any other hook. The rehydrated state's
engine copy has its `negotiated` flag cleared so the frame source's `ready` frame
re-runs the ready/negotiate handshake against the existing pending tables, while every
other rehydrated field (`submissions`,
`pendingCommands`, `pendingPrompts`, the settlement stretch and openers,
`messageAssembly`, `nextId`, `settled`, `tornDown`) passes through untouched. The
machine reads unarmed framed intakes and writes each engine reply immediately until the
engine has negotiated again — a dedicated loop, not `handshakeLoop`, because a
rehydrated state may still hold in-flight pending commands.

It then submits `open_session` for `sessionId` with no session directory, provider, or
model override, writes its frame, and reads unarmed framed intakes — the same
decode/step/reply discipline, recoverable parse failures accumulating in `parseErrors`
— until the bind submission's own correlation id is finished in `submissions`. The bind outcome is
verified from the state's queued events: an `open_session` completion whose decoded
payload reports `sessionId` returns the bound state; a failure, refused completion, or a
completion reporting another session id raises
`SessionError.attachSessionUnknown sessionId`. -/
async def attach (ops : HookInterface) (sessionId : String)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  if state.tornDown then
    throw (.submissionAfterTeardown)
  else
    let spawned : Except String Unit :=
      await (LeanIn.Async.Machine.awaitOp ops (HookOp.spawn))
    match spawned with
    | .error detail => throw (.spawnFailed detail)
    | .ok () =>
        let s0 : SessionDriverState :=
          { state with engine := { state.engine with negotiated := false } }
        let s1 : SessionDriverState :=
          await (attachNegotiateLoop.run ops s0)
        let _bindId : String := toString s1.engine.nextId
        let s2 : SessionDriverState :=
          await (send.run ops s1
            (.open_session { sessionDir := none, sessionId := some sessionId,
                             provider := none, modelId := none }))
        let s3 : SessionDriverState :=
          await (attachBindLoop.run ops _bindId s2)
        if bindVerified _bindId sessionId s3.events then
          return s3
        else
          throw (.attachSessionUnknown sessionId)

/-! ## State snapshot and restore -/

private abbrev JObject := Std.TreeMap.Raw String Lean.Json compare

private def jsonStr (s : String) : Lean.Json := .str s

private def jsonBool (b : Bool) : Lean.Json := .bool b

private def jsonNat (n : Nat) : Lean.Json := .num (Lean.JsonNumber.fromNat n)

private def jsonArray {α} (encode : α → Lean.Json) (values : List α) : Lean.Json :=
  .arr (values.map encode).toArray

private def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

private def encodeHex (bytes : ByteArray) : String :=
  bytes.data.foldl
    (fun acc byte =>
      let n := byte.toNat
      (acc.push (hexDigit (n / 16))).push (hexDigit (n % 16)))
    ""

private def hexNibble (c : Char) : Option Nat :=
  let n := c.toNat
  if n >= 48 && n <= 57 then some (n - 48)
  else if n >= 97 && n <= 102 then some (n - 87)
  else if n >= 65 && n <= 70 then some (n - 55)
  else none

private def decodeHexChunk (ctx : String) (s : String) : Except String ByteArray :=
  let rec go (cs : List Char) (acc : Array UInt8) : Except String (Array UInt8) :=
    match cs with
    | [] => .ok acc
    | hi :: lo :: rest =>
        match hexNibble hi, hexNibble lo with
        | some high, some low =>
            go rest (acc.push (UInt8.ofNat (high * 16 + low)))
        | _, _ => .error s!"{ctx}: invalid hex byte in framing chunk"
    | [_] => .error s!"{ctx}: odd-length hex framing chunk"
  match go s.toList #[] with
  | .ok arr => .ok (ByteArray.mk arr)
  | .error error => .error error

private def encodeFraming (framing : SessionFraming) : Lean.Json :=
  Lean.Json.mkObj [
    ("chunks", jsonArray (fun bytes => jsonStr (encodeHex bytes)) framing.chunks),
    ("scanned", jsonNat framing.scanned)
  ]

private def encodeSubmissionState : SubmissionState → String
  | .awaiting => "awaiting"
  | .finished => "finished"

private def encodePromptProgress : PromptProgress → String
  | .awaitingResult => "awaitingResult"
  | .completed => "completed"

private def encodeMessageId : Option String → Lean.Json
  | none => .null
  | some id => jsonStr id

private def encodePendingCommand (entry : String × String) : Lean.Json :=
  Lean.Json.mkObj [("id", jsonStr entry.1), ("command", jsonStr entry.2)]

private def encodePendingPrompt (entry : String × PromptProgress) : Lean.Json :=
  Lean.Json.mkObj
    [("id", jsonStr entry.1), ("progress", jsonStr (encodePromptProgress entry.2))]

private def encodeSubmission (entry : String × SubmissionRecord) : Lean.Json :=
  Lean.Json.mkObj [
    ("id", jsonStr entry.1),
    ("command", jsonStr entry.2.command),
    ("status", jsonStr (encodeSubmissionState entry.2.status))
  ]

private def encodeMessageAssembly (entry : Option String × AssistantMessage) : Lean.Json :=
  Lean.Json.mkObj [
    ("messageId", encodeMessageId entry.1),
    ("message", jsonStr (encodeFrame (.message_end (.assistant entry.2) none)))
  ]

private def snapshotShapeError (ctx : String) (j : Lean.Json) (expected : String) :
    Except String α :=
  .error s!"{ctx}: expected {expected}, got {Lean.Json.compress j}"

private def decodeSnapshotObj (ctx : String) : Lean.Json → Except String JObject
  | .obj o => .ok o
  | j => snapshotShapeError ctx j "object"

private def snapshotField (ctx : String) (o : JObject) (key : String) :
    Except String Lean.Json :=
  match o.get? key with
  | some value => .ok value
  | none => .error s!"{ctx}: missing field '{key}'"

private def decodeSnapshotField {α} (ctx : String) (o : JObject) (key : String)
    (decode : String → Lean.Json → Except String α) : Except String α := do
  let value ← snapshotField ctx o key
  decode s!"{ctx}.{key}" value

private def decodeSnapshotString (ctx : String) : Lean.Json → Except String String
  | .str s => .ok s
  | j => snapshotShapeError ctx j "string"

private def decodeSnapshotBool (ctx : String) : Lean.Json → Except String Bool
  | .bool b => .ok b
  | j => snapshotShapeError ctx j "boolean"

private def decodeSnapshotNat (ctx : String) (j : Lean.Json) : Except String Nat :=
  match j.getNat? with
  | .ok n => .ok n
  | .error error => .error s!"{ctx}: {error}"

private def decodeSnapshotOptionalString (ctx : String) :
    Lean.Json → Except String (Option String)
  | .null => .ok none
  | .str s => .ok (some s)
  | j => snapshotShapeError ctx j "null or string"

private def decodeSnapshotList {α} (decode : String → Lean.Json → Except String α) :
    String → Lean.Json → Except String (List α)
  | ctx, .arr entries => entries.toList.mapM (decode ctx)
  | ctx, j => snapshotShapeError ctx j "array"

private def decodeSubmissionState (ctx : String) : Lean.Json → Except String SubmissionState
  | .str "awaiting" => .ok .awaiting
  | .str "finished" => .ok .finished
  | .str other =>
      .error s!"{ctx}: expected 'awaiting' or 'finished', got '{other}'"
  | j => snapshotShapeError ctx j "string"

private def decodePromptProgress (ctx : String) : Lean.Json → Except String PromptProgress
  | .str "awaitingResult" => .ok .awaitingResult
  | .str "completed" => .ok .completed
  | .str other =>
      .error s!"{ctx}: expected 'awaitingResult' or 'completed', got '{other}'"
  | j => snapshotShapeError ctx j "string"

private def decodePendingCommand (ctx : String) (j : Lean.Json) :
    Except String (String × String) := do
  let o ← decodeSnapshotObj ctx j
  let id ← decodeSnapshotField ctx o "id" decodeSnapshotString
  let command ← decodeSnapshotField ctx o "command" decodeSnapshotString
  pure (id, command)

private def decodePendingPrompt (ctx : String) (j : Lean.Json) :
    Except String (String × PromptProgress) := do
  let o ← decodeSnapshotObj ctx j
  let id ← decodeSnapshotField ctx o "id" decodeSnapshotString
  let progress ← decodeSnapshotField ctx o "progress" decodePromptProgress
  pure (id, progress)

private def decodeSubmission (ctx : String) (j : Lean.Json) :
    Except String (String × SubmissionRecord) := do
  let o ← decodeSnapshotObj ctx j
  let id ← decodeSnapshotField ctx o "id" decodeSnapshotString
  let command ← decodeSnapshotField ctx o "command" decodeSnapshotString
  let status ← decodeSnapshotField ctx o "status" decodeSubmissionState
  pure (id, { command := command, status := status })

private def decodeMessageAssembly (ctx : String) (maxFrameBytes : Nat)
    (j : Lean.Json) : Except String (Option String × AssistantMessage) := do
  let o ← decodeSnapshotObj ctx j
  let messageId ← decodeSnapshotField ctx o "messageId" decodeSnapshotOptionalString
  let encoded ← decodeSnapshotField ctx o "message" decodeSnapshotString
  match decodeFrame maxFrameBytes (String.toUTF8 encoded) with
  | .ok (.message_end (.assistant message) _) => pure (messageId, message)
  | .ok _ =>
      .error s!"{ctx}.message: expected an assistant message_end frame, got \
        {Lean.Json.compress (Lean.Json.str encoded)}"
  | .error error =>
      .error s!"{ctx}.message: invalid encoded assistant message: {reprStr error}"

private def decodeFraming (ctx : String) (j : Lean.Json) : Except String SessionFraming := do
  let o ← decodeSnapshotObj ctx j
  let chunkStrings ← decodeSnapshotField ctx o "chunks"
    (decodeSnapshotList decodeSnapshotString)
  let chunks ← chunkStrings.mapM (decodeHexChunk s!"{ctx}.chunks")
  let scanned ← decodeSnapshotField ctx o "scanned" decodeSnapshotNat
  let buffered := chunks.foldl (fun n chunk => n + chunk.size) 0
  pure { chunks := chunks, buffered := buffered, scanned := scanned }

/-- Serialize the rehydratable fields of a driver state to a JSON object: the engine's
`maxFrameBytes`, `nextId`, `pendingCommands`, `pendingPrompts`, `negotiated`,
`supportsBashExcludeFromContext` and `settled`; the assembler's
`maxReassembledBytes` cap; the in-flight message assemblies (`messageId` and a
`message_end` wire encoding of each assembled `AssistantMessage`); `submissions`
(command and status); `stretchOpen`, `stretchOpeners` and `tornDown`; and the framing
buffer (`framing.chunks` as hex-encoded raw chunks in newest-first order plus
`framing.scanned`), restored with identical chunk boundaries and scan cursor.

A snapshot is valid only between complete intakes: the chunk assembler must be idle
(no pending chunk sequence), because `ChunkAssembler.pending` is private and the
snapshot records only its public reassembly cap. `events` and `parseErrors` are
ephemeral and are not serialized.

A restored snapshot rebuilds each in-flight assembly through a `.done` event, which
renumbers content blocks from zero: if the original stream used non-contiguous
`contentIndex` values, subsequent deltas for that message target the renumbered blocks
and the rebuilt assembly diverges. `message_end` remains authoritative and the engine's
existing `messageMismatch` observation reports the divergence. Snapshots are exact for
contiguous streams, the protocol's real shape anchored by SS28-SS29. -/
def snapshot (state : SessionDriverState) : Lean.Json :=
  Lean.Json.mkObj [
    ("maxFrameBytes", jsonNat state.engine.maxFrameBytes),
    ("nextId", jsonNat state.engine.nextId),
    ("pendingCommands", jsonArray encodePendingCommand state.engine.pendingCommands),
    ("pendingPrompts", jsonArray encodePendingPrompt state.engine.pendingPrompts),
    ("negotiated", jsonBool state.engine.negotiated),
    ("supportsBashExcludeFromContext",
      jsonBool state.engine.supportsBashExcludeFromContext),
    ("settled", jsonBool state.engine.settled),
    ("assemblerMaxReassembledBytes",
      jsonNat state.engine.assembler.maxReassembledBytes),
    ("messageAssemblies",
      jsonArray encodeMessageAssembly state.engine.messageAssembly.snapshot),
    ("submissions", jsonArray encodeSubmission state.submissions),
    ("stretchOpen", jsonBool state.stretchOpen),
    ("stretchOpeners", jsonArray jsonStr state.stretchOpeners),
    ("tornDown", jsonBool state.tornDown),
    ("framing", encodeFraming state.framing)
  ]

/-- Rebuild a driver state from the JSON object `Session.snapshot` produces. Every
serialized field is restored in order (pending tables, submissions, message
assemblies, stretch bookkeeping, teardown flag), each assistant message payload is
recovered by decoding its embedded `message_end` frame under the snapshot's recorded
`maxFrameBytes` frame limit, and the accumulator is rebuilt by folding `apply` over
`.done` events carrying the decoded messages so entry order is preserved.

The queued observation `events` and `parseErrors` are ephemeral and restore empty. The
chunk assembler resets to idle `ChunkAssembler.new` at the recorded reassembly cap: a
snapshot is valid only between complete intakes, so no partial chunk sequence is
carried across. Rebuilding each in-flight assembly through `.done` renumbers its
content blocks from zero: if the original stream used non-contiguous `contentIndex`
values, subsequent deltas for that message target the renumbered blocks and the
rebuilt assembly diverges. `message_end` remains authoritative and the engine's
existing `messageMismatch` observation reports the divergence; snapshots are exact for
contiguous streams (the protocol's real shape, anchored by SS28-SS29). A malformed
snapshot raises a descriptive `Except String` error. -/
def restore (json : Lean.Json) : Except String SessionDriverState := do
  let ctx := "session snapshot"
  let o ← decodeSnapshotObj ctx json
  let maxFrameBytes ← decodeSnapshotField ctx o "maxFrameBytes" decodeSnapshotNat
  let nextId ← decodeSnapshotField ctx o "nextId" decodeSnapshotNat
  let pendingCommands ← decodeSnapshotField ctx o "pendingCommands"
    (decodeSnapshotList decodePendingCommand)
  let pendingPrompts ← decodeSnapshotField ctx o "pendingPrompts"
    (decodeSnapshotList decodePendingPrompt)
  let negotiated ← decodeSnapshotField ctx o "negotiated" decodeSnapshotBool
  let supportsBashExcludeFromContext ← decodeSnapshotField ctx o
    "supportsBashExcludeFromContext" decodeSnapshotBool
  let settled ← decodeSnapshotField ctx o "settled" decodeSnapshotBool
  let assemblerCap ← decodeSnapshotField ctx o "assemblerMaxReassembledBytes"
    decodeSnapshotNat
  let messageAssemblies ← decodeSnapshotField ctx o "messageAssemblies"
    (decodeSnapshotList (fun c => decodeMessageAssembly c maxFrameBytes))
  let submissions ← decodeSnapshotField ctx o "submissions"
    (decodeSnapshotList decodeSubmission)
  let stretchOpen ← decodeSnapshotField ctx o "stretchOpen" decodeSnapshotBool
  let stretchOpeners ← decodeSnapshotField ctx o "stretchOpeners"
    (decodeSnapshotList decodeSnapshotString)
  let tornDown ← decodeSnapshotField ctx o "tornDown" decodeSnapshotBool
  let framing ← decodeSnapshotField ctx o "framing" decodeFraming
  let messageAssembly :=
    messageAssemblies.foldl
      (fun acc entry => acc.apply entry.1 (.done .stop entry.2))
      AssistantMessageAccumulator.new
  pure {
    engine := {
      assembler := ChunkAssembler.new assemblerCap
      maxFrameBytes := maxFrameBytes
      nextId := nextId
      pendingCommands := pendingCommands
      pendingPrompts := pendingPrompts
      negotiated := negotiated
      supportsBashExcludeFromContext := supportsBashExcludeFromContext
      settled := settled
      messageAssembly := messageAssembly
    }
    framing := framing
    submissions := submissions
    events := []
    stretchOpen := stretchOpen
    stretchOpeners := stretchOpeners
    tornDown := tornDown
    parseErrors := []
  }

end Session
