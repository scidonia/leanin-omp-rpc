import OmpRpc.Value
import OmpRpc.Wire
import OmpRpc.Chunk

/-!
# Session engine

The pure protocol engine for the omp session RPC protocol. The engine is a deterministic
state machine over `Frame` values: `Engine.submit` renders a host request to an outgoing
command frame with an engine-assigned correlation id, and `Engine.step` consumes the
incoming frame stream and reports typed outcomes, outgoing replies, and the next state.

Intake embeds the v2 chunk assembler: every incoming frame is offered to `pushChunk`
first. A non-chunk frame while the assembler is idle passes through to the frame
handlers; a chunk sequence accumulates until its final chunk completes, after which the
reassembled bytes are decoded with `decodeFrame` under the advertised frame limit and the
decoded frame is fed through the same step. Chunk and wire refusals surface as the
corresponding typed `EngineError`.

Responses are correlated by their id through the in-flight command table, independent of
emission order: the matching outcome carries the response id, the command name recorded
at submission, and the response frame itself. An accepted `prompt` completes exactly once:
a successful `prompt` response whose `promptAck` carries `agentInvoked := some false`
completes it locally, otherwise its matching `prompt_result` completes it. A failed
`prompt` response means the prompt was not accepted and drops the pending entry.

The intake also reduces the event stream to yield-versus-settled transitions: a
yielding `agent_end` (`yielded := some true`) yields control, and a `prompt_result`
with `sessionSettled := true` settles the session. A bare `session_settled` frame
settles the session only while no prompt in `pendingPrompts` is still `awaitingResult`:
a bare frame received while a prompt awaits its terminal result cannot be that prompt's
settlement and is the deferred twin of an earlier settlement, so it is swallowed with
no outcome and the state unchanged. The settled transition is sticky and emitted
exactly once; events carrying neither marker produce no transition. Streaming message
frames reduce through the pure `AssistantMessageAccumulator` from `OmpRpc.Message`:
`message_start` records an assistant message, `message_update` applies its typed
`AssistantMessageEvent` keyed by optional `messageId` and emits one raw `messageDelta`
outcome carrying that typed event, and `message_end` emits
`messageDelivered` carrying the frame's
delivered message and drops the in-flight assembly. When the end frame's message differs
from the assembled assistant message beyond the end-only completion metadata omp stamps
only at completion (`completedAt`, excluded from both sides by
`AssistantMessage.matchesStream`), the engine appends a `messageMismatch` observation
naming the messageId and the unmasked assembly; the end frame stays authoritative and
the mismatch is never a refusal. A tool result is not streamed: its `message_end` always
emits `messageDelivered` with the full message, including `details`, and neither compares
with nor drops an in-flight assembly. For every other role a `message_end` without an
in-flight assembly emits nothing. Message frames are never refused. Frames outside the
typed tiers decode to `unknown_frame` carrying the raw frame JSON, and the engine
observes those whose `type` member names one of the seven tier-3 protocol events
(`model_changed`, `thinking_level_changed`, `retry_fallback_applied`,
`retry_fallback_succeeded`, `auto_retry_start`, `auto_retry_end`,
`extension_ui_request`) as one typed `tier3Event` outcome naming the event kind with the
raw frame JSON as its lossless payload; an unknown `type` outside those seven leaves the
state unchanged. Other frames that carry no observable transition leave the state
unchanged.

Protocol negotiation is decided once from the `ready` frame's advertised versions: the
offered list is `supportedProtocolVersions` when present, else `[protocolVersion]` when
present, else empty. When version 2 is offered the engine immediately replies with an
engine-assigned `negotiate_protocol` command for version 2 and records the negotiation;
otherwise it refuses with `EngineError.protocolUnsupported` naming the offered versions.
A second `ready` frame after negotiation is refused as `EngineError.duplicateReady`, so
negotiation is never emitted twice.

The `ready` frame's `supportsBashExcludeFromContext := some true` records the bash
capability. `submit` withholds a `bash` request's `excludeFromContext` (renders it as
`none`) unless that capability is advertised; before any ready frame the capability is
absent, so the field is withheld then too. The command still sends.
-/

/-- Lifecycle of a submitted prompt in the pending-prompt table. A completed entry stays
in the table so a later terminator for the same id is reported as stale instead of
completing the prompt a second time. -/
inductive PromptProgress where
  /-- The prompt was accepted (or awaits its response) and still owes its completion. -/
  | awaitingResult
  /-- The prompt has completed once; no second completion is owed. -/
  | completed
  deriving BEq, Inhabited

/-- How an accepted prompt completed. -/
inductive PromptCompletion where
  /-- Completed locally by the prompt response's `promptAck` with
  `agentInvoked := some false`; no `prompt_result` will follow. -/
  | localAck (ack : PromptAck)
  /-- Completed by the matching `prompt_result` frame, carrying its terminal status and
  failure detail. -/
  | result (agentInvoked : Bool) (status : PromptStatus) (error : Option PromptError)
  deriving BEq, Inhabited

/-- Pure engine state, a plain public data record. -/
structure EngineState where
  /-- The embedded v2 chunk reassembler, carrying the reassembly cap. -/
  assembler : ChunkAssembler := ChunkAssembler.new
  /-- Advertised maximum frame size in bytes, applied when decoding a reassembled frame. -/
  maxFrameBytes : Nat := defaultMaxFrameBytes
  /-- Next correlation id assigned by `Engine.submit` and the negotiation reply. -/
  nextId : Nat := 1
  /-- In-flight command table: correlation id to the command name submitted under it. -/
  pendingCommands : List (String × String) := []
  /-- Pending-prompt table: correlation id to its completion lifecycle. -/
  pendingPrompts : List (String × PromptProgress) := []
  /-- Whether a `ready` frame advertising protocol version 2 launched negotiation. Once
  set, a duplicate `ready` frame is refused rather than negotiated a second time. -/
  negotiated : Bool := false
  /-- Whether a `ready` frame advertised `supportsBashExcludeFromContext := some true`.
  Until then the capability set is empty and `bash` withholds `excludeFromContext`. -/
  supportsBashExcludeFromContext : Bool := false
  /-- Sticky settled flag: once a settlement is observed it stays set and no second
  settled transition is emitted. -/
  settled : Bool := false
  /-- In-flight assistant message streaming accumulator, keyed by optional wire
  `messageId`. Fresh in `EngineState.new`. -/
  messageAssembly : AssistantMessageAccumulator := AssistantMessageAccumulator.new
  deriving BEq, Inhabited

/-- A fresh engine state with the default frame limits, an idle assembler, correlation
ids starting at 1, no pending commands or prompts, no negotiation or advertised
capability, and no settlement recorded. -/
def EngineState.new : EngineState :=
  { assembler := ChunkAssembler.new
    maxFrameBytes := defaultMaxFrameBytes
    nextId := 1
    pendingCommands := []
    pendingPrompts := []
    negotiated := false
    supportsBashExcludeFromContext := false
    settled := false
    messageAssembly := AssistantMessageAccumulator.new }

/-- A host-issued request the engine renders to an outgoing command frame. -/
inductive EngineRequest where
  /-- Submit a prompt (`prompt`). -/
  | prompt (params : PromptParams)
  /-- Run a shell command (`bash`). -/
  | bash (params : BashParams)
  deriving BEq, Inhabited

/-- The tier-3 protocol event kinds an unknown frame may name through its `type` member.
-/
inductive Tier3EventKind where
  /-- A `model_changed` event. -/
  | modelChanged
  /-- A `thinking_level_changed` event. -/
  | thinkingLevelChanged
  /-- A `retry_fallback_applied` event. -/
  | retryFallbackApplied
  /-- A `retry_fallback_succeeded` event. -/
  | retryFallbackSucceeded
  /-- An `auto_retry_start` event. -/
  | autoRetryStart
  /-- An `auto_retry_end` event. -/
  | autoRetryEnd
  /-- An `extension_ui_request` event. -/
  | extensionUiRequest
  deriving BEq, Inhabited

namespace Tier3EventKind

/-- Map a frame's `type` wire name to its tier-3 event kind, or `none` when the name is
not one of the seven tier-3 events. -/
def ofWireName? : String → Option Tier3EventKind
  | "model_changed" => some .modelChanged
  | "thinking_level_changed" => some .thinkingLevelChanged
  | "retry_fallback_applied" => some .retryFallbackApplied
  | "retry_fallback_succeeded" => some .retryFallbackSucceeded
  | "auto_retry_start" => some .autoRetryStart
  | "auto_retry_end" => some .autoRetryEnd
  | "extension_ui_request" => some .extensionUiRequest
  | _ => none

end Tier3EventKind

/-- A typed observable produced while stepping the incoming frame stream. -/
inductive EngineOutcome where
  /-- A `response` frame correlated to its request by id, regardless of emission order.
  `id` and `response` are the response's own correlation id and full frame;
  `registeredCommand` is the command name recorded when the request was submitted. -/
  | correlatedResponse (id : String) (registeredCommand : String) (response : Frame)
  /-- An accepted prompt completed exactly once, locally by its response's `promptAck`
  or by its matching `prompt_result`. -/
  | promptCompleted (id : String) (completion : PromptCompletion)
  /-- A failed `prompt` response: the prompt was not accepted, its entry was dropped,
  and no completion is owed. -/
  | promptNotAccepted (id : String) (error : Option String) (code : Option String)
  /-- A completion terminator for a prompt that had already completed; no second
  completion is emitted. -/
  | stalePromptCompletion (id : String) (completion : PromptCompletion)
  /-- A terminator frame that carries no correlation the engine can bind: a
  `response` or `prompt_result` with a missing or unknown id. -/
  | uncorrelatedFrame (frame : Frame)
  /-- The session yielded control: an `agent_end` event carried `yielded := some true`. -/
  | yielded
  /-- The session settled: the first `prompt_result` with `sessionSettled := true` or
  bare `session_settled` frame. A bare frame emits this only when no prompt is still
  `awaitingResult`; while a prompt awaits its terminal result the frame is the deferred
  twin of an earlier settlement and produces no outcome. Emitted at most once per
  state. -/
  | settled
  /-- A `message_end` frame delivered its message: either a tool result, or a message
  whose `messageId` had an in-flight assembly. `message` is the frame's delivered
  message; a tool result arrives as `AgentMessage.toolResult`, with the tool's structured
  result in `ToolResultMessage.details`. -/
  | messageDelivered (messageId : Option String) (message : AgentMessage)
  /-- A `message_end` frame's delivered message differed from the in-flight assembly
  accumulated for its `messageId` beyond the end-only completion metadata omp stamps only
  at completion (`completedAt`, excluded from both sides); `assembled` is that in-flight
  assembly unmasked. This is an observation, not a refusal: the end frame remains
  authoritative. -/
  | messageMismatch (messageId : Option String) (assembled : AssistantMessage)
  /-- A `message_update` frame carried its typed streaming event keyed by optional
  `messageId`; the raw event is passed through as the accumulator applies it. -/
  | messageDelta (messageId : Option String) (event : AssistantMessageEvent)
  /-- An unknown frame whose `type` member names one of the seven tier-3 protocol
  events. `kind` is the typed event kind; `payload` is the raw frame JSON exactly as
  `Frame.unknown_frame` carries it, the whole frame object including its `type` member,
  lossless. -/
  | tier3Event (kind : Tier3EventKind) (payload : Lean.Json)
  deriving BEq, Inhabited

/-- What one `Engine.step` observed, what it wants sent, and the next state. -/
structure EngineStep where
  /-- Typed outcomes produced by this intake. -/
  outcomes : List EngineOutcome
  /-- Outgoing frames the engine wants sent in response to this intake. -/
  replies : List Frame
  /-- The engine state after the intake. -/
  state : EngineState
  deriving BEq, Inhabited

/-- A typed refusal from the engine's intake or request path. -/
inductive EngineError where
  /-- The embedded chunk assembler refused a frame. -/
  | chunk (error : ChunkError)
  /-- Decoding a reassembled frame failed. -/
  | wire (error : WireError)
  /-- The `ready` frame offered no protocol version 2; `offered` lists the versions the
  server advertised. -/
  | protocolUnsupported (offered : List Int)
  /-- A second `ready` frame arrived after negotiation had already been launched; no
  second `negotiate_protocol` reply is emitted. -/
  | duplicateReady
  deriving BEq, Repr, Inhabited

/-- Remove the first entry with correlation id `id` from a pending table, returning its
value and the remaining entries in order. -/
private def takeEntry {α : Type} (id : String) (entries : List (String × α)) :
    Option (α × List (String × α)) :=
  let rec go (pending : List (String × α)) (seen : List (String × α)) :
      Option (α × List (String × α)) :=
    match pending with
    | [] => none
    | (key, value) :: rest =>
        if key == id then
          some (value, seen.reverse ++ rest)
        else
          go rest ((key, value) :: seen)
  go entries []

private def findPromptProgress? (id : String) (entries : List (String × PromptProgress)) :
    Option PromptProgress :=
  match entries with
  | [] => none
  | (key, progress) :: rest =>
      if key == id then some progress else findPromptProgress? id rest

private def setPromptProgress (id : String) (progress : PromptProgress)
    (entries : List (String × PromptProgress)) : List (String × PromptProgress) :=
  entries.map fun entry =>
    if entry.1 == id then (entry.1, progress) else entry

private def removePrompt (id : String) (entries : List (String × PromptProgress)) :
    List (String × PromptProgress) :=
  entries.filter fun entry => !(entry.1 == id)

private def uncorrelated (state : EngineState) (frame : Frame) : EngineStep :=
  { outcomes := [.uncorrelatedFrame frame], replies := [], state := state }

/-- Whether any prompt in the pending-prompt table still awaits its terminal result. -/
private def anyAwaitingPrompt (entries : List (String × PromptProgress)) : Bool :=
  entries.any fun entry => entry.2 == .awaitingResult

/-- Decide protocol negotiation from a `ready` frame's advertised versions and record
its limits and bash capability.

The offered-version list is `supportedProtocolVersions` when present, else
`[protocolVersion]` when present, else empty. When 2 is offered, the reply is a
`negotiate_protocol` command for version 2 under the next engine-assigned id, that id is
registered as pending, and the state records the negotiation. Otherwise the frame is
refused with `protocolUnsupported offered`. A `ready` frame after negotiation is refused
as `duplicateReady`, never a second negotiation emission. -/
private def handleReady (state : EngineState) (protocolVersion : Option Int)
    (supportedProtocolVersions : Option (List Int)) (maxFrameBytes : Option Int)
    (maxReassembledFrameBytes : Option Int) (supportsBash : Option Bool) :
    Except EngineError EngineStep :=
  if state.negotiated then
    .error .duplicateReady
  else
    let offered :=
      match supportedProtocolVersions with
      | some versions => versions
      | none =>
          match protocolVersion with
          | some version => [version]
          | none => []
    if offered.contains 2 then
      let id := toString state.nextId
      let reply := Frame.negotiate_protocol (some id) { protocolVersion := 2 }
      let frameLimit :=
        match maxFrameBytes with
        | some limit => if limit ≥ 0 then limit.toNat else defaultMaxFrameBytes
        | none => defaultMaxFrameBytes
      let cap :=
        match maxReassembledFrameBytes with
        | some bytes => if bytes ≥ 0 then bytes.toNat else defaultMaxReassembledBytes
        | none => defaultMaxReassembledBytes
      .ok { outcomes := []
            replies := [reply]
            state := { state with
              maxFrameBytes := frameLimit
              assembler := ChunkAssembler.new cap
              nextId := state.nextId + 1
              pendingCommands :=
                state.pendingCommands ++ [(id, "negotiate_protocol")]
              negotiated := true
              supportsBashExcludeFromContext := supportsBash == some true } }
    else
      .error (.protocolUnsupported offered)

/-- Record a settlement transition after `outcomes`, emitting the settled outcome on the
first settlement only. Once the sticky flag is set, the transition is never repeated and
the state is unchanged. -/
private def settle (state : EngineState) (outcomes : List EngineOutcome) : EngineStep :=
  if state.settled then
    { outcomes := outcomes, replies := [], state := state }
  else
    { outcomes := outcomes ++ [.settled]
      replies := []
      state := { state with settled := true } }

/-- Settle one `response` frame: correlate it through the in-flight command table and
apply the exactly-once prompt completion rules. -/
private def handleResponse (state : EngineState) (frame : Frame) (id : Option String)
    (success : Bool) (data : ResponseData) (error : Option String)
    (code : Option String) : EngineStep :=
  match id with
  | none => uncorrelated state frame
  | some rid =>
      match takeEntry rid state.pendingCommands with
      | none => uncorrelated state frame
      | some (registeredCommand, remaining) =>
          let state' := { state with pendingCommands := remaining }
          let responseOutcome :=
            EngineOutcome.correlatedResponse rid registeredCommand frame
          match findPromptProgress? rid state'.pendingPrompts with
          | none =>
              { outcomes := [responseOutcome], replies := [], state := state' }
          | some .completed =>
              if success then
                match data with
                | .promptAck ack =>
                    if ack.agentInvoked == some false then
                      { outcomes :=
                          [responseOutcome, .stalePromptCompletion rid (.localAck ack)]
                        replies := []
                        state := state' }
                    else
                      { outcomes := [responseOutcome], replies := [], state := state' }
                | _ =>
                    { outcomes := [responseOutcome], replies := [], state := state' }
              else
                { outcomes := [responseOutcome], replies := [], state := state' }
          | some .awaitingResult =>
              if success then
                match data with
                | .promptAck ack =>
                    if ack.agentInvoked == some false then
                      { outcomes :=
                          [responseOutcome, .promptCompleted rid (.localAck ack)]
                        replies := []
                        state := { state' with
                          pendingPrompts :=
                            setPromptProgress rid .completed state'.pendingPrompts } }
                    else
                      { outcomes := [responseOutcome], replies := [], state := state' }
                | _ =>
                    { outcomes := [responseOutcome], replies := [], state := state' }
              else
                { outcomes := [responseOutcome, .promptNotAccepted rid error code]
                  replies := []
                  state := { state' with
                    pendingPrompts := removePrompt rid state'.pendingPrompts } }

/-- Settle one `prompt_result` frame: complete a still-pending prompt exactly once,
report a completed prompt as stale, and surface an unknown id as uncorrelated. -/
private def handlePromptResult (state : EngineState) (frame : Frame) (id : Option String)
    (agentInvoked : Bool) (status : PromptStatus) (error : Option PromptError) :
    EngineStep :=
  let completion := PromptCompletion.result agentInvoked status error
  match id with
  | none => uncorrelated state frame
  | some rid =>
      match findPromptProgress? rid state.pendingPrompts with
      | none => uncorrelated state frame
      | some .awaitingResult =>
          { outcomes := [.promptCompleted rid completion]
            replies := []
            state := { state with
              pendingPrompts := setPromptProgress rid .completed state.pendingPrompts } }
      | some .completed =>
          { outcomes := [.stalePromptCompletion rid completion]
            replies := []
            state := state }

/-- Handle one non-chunk frame that the assembler passed through untouched. -/
private def handleFrame (state : EngineState) (frame : Frame) :
    Except EngineError EngineStep :=
  match frame with
  | .ready protocolVersion supportedProtocolVersions maxFrameBytes
      maxReassembledFrameBytes supportsBash =>
      handleReady state protocolVersion supportedProtocolVersions maxFrameBytes
        maxReassembledFrameBytes supportsBash
  | .response id _ success data error code =>
      .ok (handleResponse state frame id success data error code)
  | .prompt_result id agentInvoked status error sessionSettled =>
      let stepped := handlePromptResult state frame id agentInvoked status error
      .ok (if sessionSettled then settle stepped.state stepped.outcomes else stepped)
  | .session_settled =>
      -- A bare settle while any prompt awaits its result is the deferred twin of an
      -- earlier settlement, not a new settlement.
      if anyAwaitingPrompt state.pendingPrompts then
        .ok { outcomes := [], replies := [], state := state }
      else
        .ok (settle state [])
  | .agent_end _ _ _ (some true) _ _ _ =>
      .ok { outcomes := [.yielded], replies := [], state := state }
  | .message_start message messageId =>
      let state' :=
        match message with
        | .assistant m =>
            { state with
              messageAssembly := state.messageAssembly.apply messageId (.start m) }
        | _ => state
      .ok { outcomes := [], replies := [], state := state' }
  | .message_update _ assistantMessageEvent messageId =>
      .ok { outcomes := [.messageDelta messageId assistantMessageEvent], replies := []
            state := { state with
              messageAssembly :=
                state.messageAssembly.apply messageId assistantMessageEvent } }
  | .message_end (.toolResult result) messageId =>
      -- A tool result is never streamed, so no in-flight assembly belongs to it.
      .ok { outcomes := [.messageDelivered messageId (.toolResult result)]
            replies := []
            state := state }
  | .message_end message messageId =>
      match state.messageAssembly.assemble? messageId with
      | none => .ok { outcomes := [], replies := [], state := state }
      | some assembled =>
          let delivered := EngineOutcome.messageDelivered messageId message
          let same :=
            match message with
            | .assistant deliveredAssistant => deliveredAssistant.matchesStream assembled
            | _ => false
          let outcomes :=
            if same then
              [delivered]
            else
              [delivered, .messageMismatch messageId assembled]
          .ok { outcomes := outcomes, replies := []
                state := { state with
                  messageAssembly := state.messageAssembly.forget messageId } }
  | .unknown_frame raw =>
      match raw with
      | .obj o =>
          match o.get? "type" with
          | some (.str name) =>
              match Tier3EventKind.ofWireName? name with
              | some kind =>
                  .ok { outcomes := [.tier3Event kind raw], replies := [], state := state }
              | none => .ok { outcomes := [], replies := [], state := state }
          | _ => .ok { outcomes := [], replies := [], state := state }
      | _ => .ok { outcomes := [], replies := [], state := state }
  | _ => .ok { outcomes := [], replies := [], state := state }

namespace Engine

/-- Feed one parsed frame to the engine.

Every frame is offered to the embedded chunk assembler first. A pending chunk sequence
yields no outcome; a completed sequence is decoded under the advertised frame limit and
the decoded frame is fed through the same step; a chunk or wire refusal returns the
corresponding typed error. Non-chunk frames while the assembler is idle are handled by
the engine's frame handlers.

A yielding `agent_end` produces the `yielded` transition. A `prompt_result` with
`sessionSettled := true` produces the `settled` transition on the first settlement only,
sticky in `EngineState.settled`. A bare `session_settled` frame produces the `settled`
transition only while no prompt in `pendingPrompts` is still `awaitingResult`; while a
prompt awaits its terminal result the bare frame is the deferred twin of an earlier
settlement and produces no outcome, leaving the state unchanged. A `ready` frame
advertising version 2 produces a `negotiate_protocol` reply and records the negotiation;
a `ready` frame offering no version 2 is refused as `protocolUnsupported`, and a repeat
`ready` after negotiation as `duplicateReady`. A `message_start` records an assistant
message in
`EngineState.messageAssembly`, a `message_update` applies its assistant message event
keyed by optional `messageId` and emits one raw `messageDelta` outcome carrying that
typed event, and a `message_end` with an in-flight assembly emits
`messageDelivered` carrying the delivered message, appends `messageMismatch` naming the
unmasked assembly when the frame's message differs from that assembled assistant message
beyond the end-only completion metadata (`completedAt`, excluded from both sides), and
drops the assembly; the end frame remains authoritative and the mismatch is an
observation, not a refusal. A `message_update` without a prior start seeds from its event
snapshot. A `message_end` carrying a tool result always emits `messageDelivered`, never
`messageMismatch`, and leaves `messageAssembly` unchanged; for every other role a
`message_end` without an in-flight assembly produces no outcome. An
`unknown_frame` whose raw frame JSON has a `type` member naming one of the seven tier-3
protocol events (`model_changed`, `thinking_level_changed`, `retry_fallback_applied`,
`retry_fallback_succeeded`, `auto_retry_start`, `auto_retry_end`, `extension_ui_request`)
produces one `tier3Event` outcome carrying that typed kind and the raw frame JSON
unchanged; an `unknown_frame` naming none of the seven produces no outcome. Other frames
leave the state unchanged and produce no outcome. -/
partial def step (state : EngineState) (frame : Frame) :
    Except EngineError EngineStep :=
  match pushChunk state.assembler frame with
  | .error err => .error (.chunk err)
  | .ok (.pending, assembler) =>
      .ok { outcomes := [], replies := [], state := { state with assembler := assembler } }
  | .ok (.passthrough echoed, assembler) =>
      handleFrame { state with assembler := assembler } echoed
  | .ok (.complete bytes, assembler) =>
      match decodeFrame state.maxFrameBytes bytes with
      | .error err => .error (.wire err)
      | .ok decoded => step { state with assembler := assembler } decoded

/-- Render a host request to an outgoing command frame with an engine-assigned
correlation id, and register the pending entry for its response.

Ids are decimal strings from the state's monotonic counter, starting at "1", consumed on
every submission. A `prompt` request also registers in the pending-prompt table awaiting
its completion; a `bash` request registers only its command entry. A `bash` request's
`excludeFromContext` is rendered as the caller gave it only when the state records the
advertised bash capability; otherwise the field is withheld as `none` while the command
still sends. -/
def submit (state : EngineState) (request : EngineRequest) :
    Except EngineError (Frame × EngineState) :=
  match request with
  | .prompt params =>
      let id := toString state.nextId
      let frame := Frame.prompt (some id) params
      let nextState := { state with
        nextId := state.nextId + 1
        pendingCommands := state.pendingCommands ++ [(id, "prompt")]
        pendingPrompts :=
          state.pendingPrompts ++ [(id, PromptProgress.awaitingResult)] }
      .ok (frame, nextState)
  | .bash params =>
      let id := toString state.nextId
      let renderedParams :=
        if state.supportsBashExcludeFromContext then
          params
        else
          { params with excludeFromContext := none }
      let frame := Frame.bash (some id) renderedParams
      let nextState := { state with
        nextId := state.nextId + 1
        pendingCommands := state.pendingCommands ++ [(id, "bash")] }
      .ok (frame, nextState)

end Engine
