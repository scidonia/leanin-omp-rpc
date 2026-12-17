import Lean.Data.Json

/-!
# Conversation message content

Pure data values for the omp session RPC protocol's conversation content: content
blocks, message roles, usage and stop reasons, streaming assistant message events, and
the pure delta reassembler. Field shapes follow the wire schema section `messageDefs2`
and the `AssistantMessageEvent` variants it defines.

The schema's `string` maps to `String`, `boolean` to `Bool`, `number` to `Float`,
`number.integer` to `Int`, and arrays to `List`. Fields marked optional (`?`) are
`Option`. Fields the schema types `JSON_OBJECT` or `unknown` stay `Lean.Json`:
`ToolCall.arguments`, `FallbackContent`'s `from` and `to`,
`AnthropicServerToolContent.block`, `providerPayload`, `details`, `meta`, and Usage's
`orchestration`, `cttl`, `server`, `credits` and `aiu`.

This module imports nothing of the package; `OmpRpc.Value` imports it, so the module
order is `Message ← Value ← Wire`.
-/

/-! ## Content blocks -/

/-- Display detail of an inline image (`messageDefs2`). -/
inductive ImageDetail where
  | auto
  | low
  | high
  | original
  deriving BEq, DecidableEq, Inhabited

/-- Inline image, also the shape hosts send with prompts (`messageDefs2`). The wire
discriminant is `type: "image"`. -/
structure ImageContent where
  data : String
  mimeType : String
  detail : Option ImageDetail
  url : Option String
  providerFile : Option Lean.Json
  deriving BEq, Inhabited

/-- Inline audio attachment carried in user or tool-result messages
(`messageDefs2`). The wire discriminant is `type: "audio"`. -/
structure AudioContent where
  data : String
  mimeType : String
  format : Option String
  sampleRate : Option Float
  durationSeconds : Option Float
  sourcePath : Option String
  deriving BEq, Inhabited

/-- Plain text content block (`messageDefs2`). The wire discriminant is `type: "text"`. -/
structure TextContent where
  text : String
  textSignature : Option String
  deriving BEq, Inhabited

/-- Thinking content block (`messageDefs2`). The wire discriminant is
`type: "thinking"`. `narration` marks prose the model addressed to the user, returned
by the provider as thinking; present it as answer text. -/
structure ThinkingContent where
  thinking : String
  thinkingSignature : Option String
  itemId : Option String
  narration : Option Bool
  deriving BEq, Inhabited

/-- Redacted thinking content block (`messageDefs2`). The wire discriminant is
`type: "redactedThinking"`. -/
structure RedactedThinkingContent where
  data : String
  deriving BEq, Inhabited

/-- A tool call content block (`messageDefs2`). The wire discriminant is
`type: "toolCall"`; `arguments` is the schema's `JSON_OBJECT` and stays raw. -/
structure ToolCall where
  id : String
  name : String
  arguments : Lean.Json
  thoughtSignature : Option String
  intent : Option String
  rawBlock : Option String
  customWireName : Option String
  providerMetadata : Option Lean.Json
  deriving BEq, Inhabited

/-- Anthropic server-side fallback boundary marker (`messageDefs2`). The wire
discriminant is `type: "fallback"`; `from` and `to` are schema `JSON_OBJECT` values
kept raw. Consumers other than Anthropic ignore it. -/
structure FallbackContent where
  «from» : Lean.Json
  to : Lean.Json
  deriving BEq, Inhabited

/-- Anthropic server-side tool block (`messageDefs2`). The wire discriminant is
`type: "anthropicServerTool"`; `block` is a schema `JSON_OBJECT` kept raw. -/
structure AnthropicServerToolContent where
  block : Lean.Json
  deriving BEq, Inhabited

/-- One item of a message's content blocks (`messageDefs2`). -/
inductive UserContent where
  | text (content : TextContent)
  | image (content : ImageContent)
  | audio (content : AudioContent)
  deriving BEq, Inhabited

/-- Message content: plain text or content blocks (`messageDefs2`). -/
inductive MessageContent where
  /-- Plain text content (`string`). -/
  | text (s : String)
  /-- Content blocks (`UserContent[]`). -/
  | blocks (blocks : List UserContent)
  deriving BEq, Inhabited

/-- One content block of an assistant message (`messageDefs2`). -/
inductive AssistantContent where
  | text (content : TextContent)
  | thinking (content : ThinkingContent)
  | redactedThinking (content : RedactedThinkingContent)
  | fallback (content : FallbackContent)
  | anthropicServerTool (content : AnthropicServerToolContent)
  | image (content : ImageContent)
  | toolCall (content : ToolCall)
  deriving BEq, Inhabited

/-! ## Usage, stop reasons, and attribution -/

/-- Who initiated a message, for billing and attribution (`messageDefs2`). -/
inductive Attribution where
  | user
  | agent
  deriving BEq, DecidableEq, Inhabited

/-- Why an assistant message stopped (`messageDefs2`). -/
inductive StopReason where
  | stop
  | length
  | toolUse
  | error
  | aborted
  deriving BEq, DecidableEq, Inhabited

/-- Per-category USD cost of one assistant message (`messageDefs2`). -/
structure UsageCost where
  input : Float
  output : Float
  cacheRead : Float
  cacheWrite : Float
  total : Float
  deriving BEq, Inhabited

/-- Token usage and provider telemetry of one assistant message (`messageDefs2`).
`orchestration`, `cttl`, `server`, `credits` and `aiu` are schema `JSON_OBJECT`
values kept raw. -/
structure Usage where
  input : Int
  output : Int
  cacheRead : Int
  cacheWrite : Int
  totalTokens : Int
  contextTokens : Option Int
  premiumRequests : Option Float
  reasoningTokens : Option Int
  orchestration : Option Lean.Json
  cttl : Option Lean.Json
  server : Option Lean.Json
  credits : Option Lean.Json
  aiu : Option Lean.Json
  aiuMissing : Option Bool
  tokensMissing : Option Bool
  cost : UsageCost
  deriving BEq, Inhabited

/-- Parent-agent IRC message carried by a steer (`messageDefs2`). Render it instead
of the model-facing `content` envelope. -/
structure ParentIrc where
  «from» : String
  body : String
  deriving BEq, Inhabited

/-! ## Message roles -/

/-- A user-role transcript message (`messageDefs2`). The wire discriminant is
`role: "user"`; `providerPayload` is a schema `JSON_OBJECT` kept raw. -/
structure UserMessage where
  content : MessageContent
  parentIrc : Option ParentIrc
  synthetic : Option Bool
  steering : Option Bool
  liveSteered : Option Bool
  historyRewriteAt : Option Float
  attribution : Option Attribution
  providerPayload : Option Lean.Json
  timestamp : Float
  deriving BEq, Inhabited

/-- A developer-role transcript message (`messageDefs2`). The wire discriminant is
`role: "developer"`; `providerPayload` is a schema `JSON_OBJECT` kept raw. -/
structure DeveloperMessage where
  content : MessageContent
  attribution : Option Attribution
  synthetic : Option Bool
  userInitiated : Option Bool
  providerPayload : Option Lean.Json
  timestamp : Float
  deriving BEq, Inhabited

/-- An assistant-role transcript message (`messageDefs2`). The wire discriminant is
`role: "assistant"`; `providerPayload` is a schema `JSON_OBJECT` kept raw. -/
structure AssistantMessage where
  content : List AssistantContent
  api : String
  provider : String
  model : String
  responseId : Option String
  upstreamProvider : Option String
  upstreamModel : Option String
  usage : Usage
  stopReason : StopReason
  errorMessage : Option String
  errorStatus : Option Int
  errorId : Option Float
  providerPayload : Option Lean.Json
  timestamp : Float
  duration : Option Float
  ttft : Option Float
  completedAt : Option Float
  deriving BEq, Inhabited

/-- Compare a `message_end` frame's delivered assistant message with the assembly of its
streamed deltas, excluding the end-only metadata omp stamps only at completion.
Observed basis (live `omp --mode rpc` capture, 2026-12-15): `completedAt` is present in
the end frame's message and absent from every `message_start` and `text_delta`/`text_end`
partial, so the reassembly of a faithful stream never carries it; it is excluded from both
sides. No sibling field is excluded: the capture's remaining metadata (content, api,
provider, model, usage, stopReason, timestamp, duration, ttft) is byte-identical between
assembly and end frame, and the error fields (`errorMessage`, `errorStatus`, `errorId`)
are absent on both sides of the capture — unobserved, therefore excluded by nothing. -/
def AssistantMessage.matchesStream (delivered streamed : AssistantMessage) : Bool :=
  { delivered with completedAt := none } == { streamed with completedAt := none }

/-- A tool-result transcript message (`messageDefs2`). The wire discriminant is
`role: "toolResult"`; `details` is schema `unknown` and stays raw. -/
structure ToolResultMessage where
  toolCallId : String
  toolName : String
  content : List UserContent
  details : Option Lean.Json
  isError : Bool
  attribution : Option Attribution
  prunedAt : Option Float
  useless : Option Bool
  noop : Option Bool
  timestamp : Float
  deriving BEq, Inhabited

/-- A shell-execution transcript message (`messageDefs2`). The wire discriminant is
`role: "bashExecution"`; `meta` is a schema `JSON_OBJECT` kept raw. -/
structure BashExecutionMessage where
  command : String
  output : String
  exitCode : Option Int
  cancelled : Bool
  truncated : Bool
  images : Option (List ImageContent)
  «meta» : Option Lean.Json
  timestamp : Float
  excludeFromContext : Option Bool
  deriving BEq, Inhabited

/-- A Python-execution transcript message (`messageDefs2`). The wire discriminant is
`role: "pythonExecution"`; `meta` is a schema `JSON_OBJECT` kept raw. -/
structure PythonExecutionMessage where
  code : String
  output : String
  exitCode : Option Int
  cancelled : Bool
  truncated : Bool
  «meta» : Option Lean.Json
  timestamp : Float
  excludeFromContext : Option Bool
  deriving BEq, Inhabited

/-- A custom transcript message (`messageDefs2`). The wire discriminant is
`role: "custom"`; `details` is schema `unknown` and stays raw. -/
structure CustomMessage where
  customType : String
  content : MessageContent
  display : Bool
  details : Option Lean.Json
  attribution : Option Attribution
  timestamp : Float
  excludeFromContext : Option Bool
  deriving BEq, Inhabited

/-- A hook transcript message (`messageDefs2`). The wire discriminant is
`role: "hookMessage"`; `details` is schema `unknown` and stays raw. -/
structure HookMessage where
  customType : String
  content : MessageContent
  display : Bool
  details : Option Lean.Json
  attribution : Option Attribution
  timestamp : Float
  deriving BEq, Inhabited

/-- A branch-summary transcript message (`messageDefs2`). The wire discriminant is
`role: "branchSummary"`. -/
structure BranchSummaryMessage where
  summary : String
  fromId : String
  timestamp : Float
  deriving BEq, Inhabited

/-- A compaction-summary transcript message (`messageDefs2`). The wire discriminant
is `role: "compactionSummary"`; `providerPayload` is a schema `JSON_OBJECT` kept raw. -/
structure CompactionSummaryMessage where
  summary : String
  shortSummary : Option String
  tokensBefore : Int
  tokensAfter : Option Int
  method : Option String
  providerPayload : Option Lean.Json
  timestamp : Float
  deriving BEq, Inhabited

/-- Why a file mention item was skipped (`messageDefs2`). -/
inductive FileMentionSkippedReason where
  | tooLarge
  | binary
  deriving BEq, DecidableEq, Inhabited

/-- One file listed by a file-mention message (`messageDefs2`). -/
structure FileMentionItem where
  path : String
  content : String
  lineCount : Option Int
  byteSize : Option Int
  skippedReason : Option FileMentionSkippedReason
  image : Option ImageContent
  deriving BEq, Inhabited

/-- A file-mention transcript message (`messageDefs2`). The wire discriminant is
`role: "fileMention"`. -/
structure FileMentionMessage where
  files : List FileMentionItem
  timestamp : Float
  deriving BEq, Inhabited

/-- A transcript message, discriminated by the wire `role` string
(`messageDefs2`). An unknown role is not a member of this union; the codec refuses
it rather than guessing a variant. -/
inductive AgentMessage where
  | user (message : UserMessage)
  | developer (message : DeveloperMessage)
  | assistant (message : AssistantMessage)
  | toolResult (message : ToolResultMessage)
  | bashExecution (message : BashExecutionMessage)
  | pythonExecution (message : PythonExecutionMessage)
  | custom (message : CustomMessage)
  | hookMessage (message : HookMessage)
  | branchSummary (message : BranchSummaryMessage)
  | compactionSummary (message : CompactionSummaryMessage)
  | fileMention (message : FileMentionMessage)
  deriving BEq, Inhabited

/-! ## Streaming assistant message events -/

/-- Reason of a `done` assistant message event (`messageDefs2`): the terminal stop
reasons a completed stream reports. -/
inductive AssistantDoneReason where
  | stop
  | length
  | toolUse
  deriving BEq, DecidableEq, Inhabited

/-- Reason of an `error` assistant message event (`messageDefs2`). -/
inductive AssistantErrorReason where
  | aborted
  | error
  deriving BEq, DecidableEq, Inhabited

/-- A streaming update for one assistant message, discriminated by the wire `type`
string (`messageDefs2`). Every start/delta/end variant carries the event's
`partial` snapshot; `done` and `error` carry the terminal message as `message` and
`error` respectively. -/
inductive AssistantMessageEvent where
  /-- A stream started (`type: "start"`). -/
  | start («partial» : AssistantMessage)
  /-- A text block started at `contentIndex` (`type: "text_start"`). -/
  | textStart (contentIndex : Int) («partial» : AssistantMessage)
  /-- A text delta fragment at `contentIndex` (`type: "text_delta"`). -/
  | textDelta (contentIndex : Int) (delta : String) («partial» : AssistantMessage)
  /-- A text block ended at `contentIndex` with its final text (`type: "text_end"`). -/
  | textEnd (contentIndex : Int) (content : String) («partial» : AssistantMessage)
  /-- A thinking block started at `contentIndex` (`type: "thinking_start"`). -/
  | thinkingStart (contentIndex : Int) («partial» : AssistantMessage)
  /-- A thinking delta fragment at `contentIndex` (`type: "thinking_delta"`). -/
  | thinkingDelta (contentIndex : Int) (delta : String) («partial» : AssistantMessage)
  /-- A thinking block ended at `contentIndex` with its final text
  (`type: "thinking_end"`). -/
  | thinkingEnd (contentIndex : Int) (content : String) («partial» : AssistantMessage)
  /-- An image block ended at `contentIndex` (`type: "image_end"`). -/
  | imageEnd (contentIndex : Int) (content : ImageContent) («partial» : AssistantMessage)
  /-- A tool-call block started at `contentIndex` (`type: "toolcall_start"`). -/
  | toolCallStart (contentIndex : Int) («partial» : AssistantMessage)
  /-- A tool-call delta fragment at `contentIndex` (`type: "toolcall_delta"`). -/
  | toolCallDelta (contentIndex : Int) (delta : String) («partial» : AssistantMessage)
  /-- A tool-call block ended at `contentIndex` with the completed call
  (`type: "toolcall_end"`). -/
  | toolCallEnd (contentIndex : Int) (toolCall : ToolCall) («partial» : AssistantMessage)
  /-- The stream completed (`type: "done"`); `message` is the final message. -/
  | done (reason : AssistantDoneReason) (message : AssistantMessage)
  /-- The stream failed (`type: "error"`); `error` is the final message. -/
  | error (reason : AssistantErrorReason) (error : AssistantMessage)
  deriving BEq, Inhabited

/-! ## Delta reassembly -/

/-- Accumulated streaming state of one assistant message: the latest metadata
snapshot plus content blocks keyed by `contentIndex`. -/
structure AssistantMessageAssembly where
  /-- The assembled message: latest metadata with content blocks in ascending
  `contentIndex` order. -/
  message : AssistantMessage
  /-- Content blocks keyed by `contentIndex`, in ascending index order. -/
  private blocks : List (Int × AssistantContent)
  deriving BEq, Inhabited

private def blockAt? (blocks : List (Int × AssistantContent)) (idx : Int) :
    Option AssistantContent :=
  (blocks.find? (fun entry => entry.1 == idx)).map Prod.snd

private def putBlock (blocks : List (Int × AssistantContent)) (idx : Int)
    (block : AssistantContent) : List (Int × AssistantContent) :=
  match blocks with
  | [] => [(idx, block)]
  | (i, existing) :: rest =>
      if idx == i then
        (idx, block) :: rest
      else if idx < i then
        (idx, block) :: (i, existing) :: rest
      else
        (i, existing) :: putBlock rest idx block

private def numberedBlocks (content : List AssistantContent) :
    List (Int × AssistantContent) :=
  let rec go (i : Int) : List AssistantContent → List (Int × AssistantContent)
    | [] => []
    | block :: rest => (i, block) :: go (i + 1) rest
  go 0 content

/-- Rebuild an `AssistantMessageAssembly` from a completed message, numbering its
content blocks contiguously from zero; the block-index list stays private so the
accumulator is mutable only through `apply` and `forget`, the invariant the
message-mismatch observation relies on. -/
def AssistantMessageAssembly.ofMessage (message : AssistantMessage) :
    AssistantMessageAssembly :=
  { message := message, blocks := numberedBlocks message.content }

private def contentAt? (content : List AssistantContent) (idx : Int) :
    Option AssistantContent :=
  if idx < 0 then none else content[idx.toNat]?

private def emptyText : TextContent := { text := "", textSignature := none }

private def emptyThinking : ThinkingContent :=
  { thinking := "", thinkingSignature := none, itemId := none, narration := none }

private def emptyToolCall : ToolCall :=
  {
    id := "",
    name := "",
    arguments := Lean.Json.mkObj [],
    thoughtSignature := none,
    intent := none,
    rawBlock := none,
    customWireName := none,
    providerMetadata := none
  }

private def textFrom (block : Option AssistantContent) : Option TextContent :=
  match block with
  | some (.text t) => some t
  | _ => none

private def thinkingFrom (block : Option AssistantContent) : Option ThinkingContent :=
  match block with
  | some (.thinking t) => some t
  | _ => none

private def toolCallFrom (block : Option AssistantContent) : Option ToolCall :=
  match block with
  | some (.toolCall t) => some t
  | _ => none

private def syncAssembly (base : AssistantMessage)
    (blocks : List (Int × AssistantContent)) : AssistantMessageAssembly :=
  { message := { base with content := blocks.map Prod.snd }, blocks := blocks }

private def emptyAssembly (base : AssistantMessage) : AssistantMessageAssembly :=
  { message := { base with content := [] }, blocks := [] }

private def eventSnapshot : AssistantMessageEvent → AssistantMessage
  | .start snap => snap
  | .textStart _ snap => snap
  | .textDelta _ _ snap => snap
  | .textEnd _ _ snap => snap
  | .thinkingStart _ snap => snap
  | .thinkingDelta _ _ snap => snap
  | .thinkingEnd _ _ snap => snap
  | .imageEnd _ _ snap => snap
  | .toolCallStart _ snap => snap
  | .toolCallDelta _ _ snap => snap
  | .toolCallEnd _ _ snap => snap
  | .done _ message => message
  | .error _ error => error

/-- Apply one streaming event to the accumulated state of a single message. Text and
thinking deltas append at their `contentIndex`; end events carry the authoritative
block content, `done` and `error` carry the final message. A tool-call delta carries a
JSON fragment while `ToolCall.arguments` is a typed `Lean.Json` value, so the
accumulated call is taken from the event's `partial` snapshot and finalized by
`toolcall_end`. -/
private def applyEvent (assembly : AssistantMessageAssembly)
    (event : AssistantMessageEvent) : AssistantMessageAssembly :=
  match event with
  | .start snap =>
      { message := snap, blocks := numberedBlocks snap.content }
  | .textStart ci snap =>
      let blocks := assembly.blocks
      let block :=
        match blockAt? blocks ci, textFrom (contentAt? snap.content ci) with
        | some existing, _ => existing
        | none, some seed => AssistantContent.text { seed with text := "" }
        | none, none => AssistantContent.text emptyText
      syncAssembly snap (putBlock blocks ci block)
  | .textDelta ci delta snap =>
      let blocks := assembly.blocks
      let updated :=
        match textFrom (blockAt? blocks ci) with
        | some current =>
            AssistantContent.text { current with text := current.text ++ delta }
        | none =>
            let seed := (textFrom (contentAt? snap.content ci)).getD emptyText
            AssistantContent.text { seed with text := delta }
      syncAssembly snap (putBlock blocks ci updated)
  | .textEnd ci content snap =>
      let blocks := assembly.blocks
      let base :=
        match textFrom (blockAt? blocks ci), textFrom (contentAt? snap.content ci) with
        | some current, _ => current
        | none, some seed => seed
        | none, none => emptyText
      syncAssembly snap
        (putBlock blocks ci (.text { base with text := content }))
  | .thinkingStart ci snap =>
      let blocks := assembly.blocks
      let block :=
        match blockAt? blocks ci, thinkingFrom (contentAt? snap.content ci) with
        | some existing, _ => existing
        | none, some seed => AssistantContent.thinking { seed with thinking := "" }
        | none, none => AssistantContent.thinking emptyThinking
      syncAssembly snap (putBlock blocks ci block)
  | .thinkingDelta ci delta snap =>
      let blocks := assembly.blocks
      let updated :=
        match thinkingFrom (blockAt? blocks ci) with
        | some current =>
            AssistantContent.thinking { current with thinking := current.thinking ++ delta }
        | none =>
            let seed := (thinkingFrom (contentAt? snap.content ci)).getD emptyThinking
            AssistantContent.thinking { seed with thinking := delta }
      syncAssembly snap (putBlock blocks ci updated)
  | .thinkingEnd ci content snap =>
      let blocks := assembly.blocks
      let base :=
        match thinkingFrom (blockAt? blocks ci), thinkingFrom (contentAt? snap.content ci) with
        | some current, _ => current
        | none, some seed => seed
        | none, none => emptyThinking
      syncAssembly snap
        (putBlock blocks ci (.thinking { base with thinking := content }))
  | .imageEnd ci content snap =>
      syncAssembly snap (putBlock assembly.blocks ci (.image content))
  | .toolCallStart ci snap =>
      let blocks := assembly.blocks
      let block :=
        match blockAt? blocks ci, toolCallFrom (contentAt? snap.content ci) with
        | some existing, _ => existing
        | none, some seed => AssistantContent.toolCall seed
        | none, none => AssistantContent.toolCall emptyToolCall
      syncAssembly snap (putBlock blocks ci block)
  | .toolCallDelta ci _delta snap =>
      let blocks := assembly.blocks
      let block :=
        match toolCallFrom (contentAt? snap.content ci), blockAt? blocks ci with
        | some seed, _ => AssistantContent.toolCall seed
        | none, some existing => existing
        | none, none => AssistantContent.toolCall emptyToolCall
      syncAssembly snap (putBlock blocks ci block)
  | .toolCallEnd ci toolCall snap =>
      syncAssembly snap (putBlock assembly.blocks ci (.toolCall toolCall))
  | .done _ message =>
      { message := message, blocks := numberedBlocks message.content }
  | .error _ error =>
      { message := error, blocks := numberedBlocks error.content }

/-- Pure delta reassembler for assistant message streaming. `apply` consumes one
`(messageId, AssistantMessageEvent)` pair: content blocks accumulate by
`contentIndex`, and `assemble?` yields the assembled `AssistantMessage` for a
message id. A `done` or `error` event replaces the message with its terminal
payload. -/
structure AssistantMessageAccumulator where
  /-- Assemblies of in-flight messages keyed by the optional wire `messageId`, in
  first-seen order. -/
  private inFlight : List (Option String × AssistantMessageAssembly)
  deriving BEq, Inhabited

/-- A fresh empty accumulator. -/
def AssistantMessageAccumulator.new : AssistantMessageAccumulator :=
  { inFlight := [] }

/-- Feed one streaming event for `messageId` to the accumulator. The first event for
a message id seeds the assembly from that event's snapshot; later events update it.
Blocks are kept keyed by `contentIndex` in ascending order. -/
def AssistantMessageAccumulator.apply (acc : AssistantMessageAccumulator)
    (messageId : Option String) (event : AssistantMessageEvent) :
    AssistantMessageAccumulator :=
  let existing :=
    (acc.inFlight.find? (fun entry => entry.1 == messageId)).map Prod.snd
  let next :=
    match existing with
    | some assembly => applyEvent assembly event
    | none => applyEvent (emptyAssembly (eventSnapshot event)) event
  let inFlight :=
    if acc.inFlight.any (fun entry => entry.1 == messageId) then
      acc.inFlight.map (fun entry =>
        if entry.1 == messageId then (messageId, next) else entry)
    else
      acc.inFlight ++ [(messageId, next)]
  { inFlight := inFlight }

/-- The assembled message currently held for `messageId`, if any event has been
applied for it. -/
def AssistantMessageAccumulator.assemble? (acc : AssistantMessageAccumulator)
    (messageId : Option String) : Option AssistantMessage :=
  (acc.inFlight.find? (fun entry => entry.1 == messageId)).map (fun entry => entry.2.message)

/-- The in-flight entries of an accumulator as `(messageId, assembled)` pairs in
first-seen order; the in-flight list stays private so the accumulator is mutable only
through `apply` and `forget`, the invariant the message-mismatch observation relies
on. -/
def AssistantMessageAccumulator.snapshot (acc : AssistantMessageAccumulator) :
    List (Option String × AssistantMessage) :=
  acc.inFlight.map (fun entry => (entry.1, entry.2.message))

/-- Drop the in-flight assembly for `messageId`, if one is held. -/
def AssistantMessageAccumulator.forget (acc : AssistantMessageAccumulator)
    (messageId : Option String) : AssistantMessageAccumulator :=
  { inFlight := acc.inFlight.filter (fun entry => !(entry.1 == messageId)) }
