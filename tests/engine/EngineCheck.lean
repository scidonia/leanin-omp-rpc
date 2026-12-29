import OmpRpc.Engine
import OmpRpc.Value
import OmpRpc.Wire

/-! Executed checks for the `OmpRpc.Engine` session engine. Every scenario drives the
public `EngineState.new`, `Engine.submit`, and `Engine.step` entry points over parsed
`Frame` values (decoded from hand-written sanitized JSONL fixtures through `decodeFrame`
or built from typed values) and exits nonzero on any mismatch. -/

private def check (failures : Nat) (name : String) (ok : Bool) (detail : String := "") :
    IO Nat := do
  if ok then
    IO.println s!"PASS {name}"
    pure failures
  else
    IO.println s!"FAIL {name}: {detail}"
    pure (failures + 1)

private def stripNewline (s : String) : String :=
  match s.toList.reverse with
  | '\n' :: rest => String.ofList rest.reverse
  | _ => s

private def readText (name : String) : IO String := do
  let s ← IO.FS.readFile (System.FilePath.mk s!"fixtures/{name}")
  pure (stripNewline s)

private def loadFrame (name : String) : IO Frame := do
  let text ← readText name
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 text) with
  | .ok frame => pure frame
  | .error err => throw (IO.userError s!"fixture {name} decode failed: {reprStr err}")

private def bashParams (command : String) : BashParams :=
  { command := command, excludeFromContext := none }

private def promptParams (message : String) : PromptParams :=
  { message := message, images := none, streamingBehavior := none }

private def statusStr : PromptStatus → String
  | .completed => "completed"
  | .aborted => "aborted"
  | .error => "error"

private def promptErrorStr : Option PromptError → String
  | none => "none"
  | some e => s!"some({e.message})"

private def completionStr : PromptCompletion → String
  | .localAck ack => s!"localAck(agentInvoked={reprStr ack.agentInvoked})"
  | .result agentInvoked status error =>
      s!"result({agentInvoked},{statusStr status},{promptErrorStr error})"

private def assistantEventStr : AssistantMessageEvent → String
  | .start _ => "start"
  | .textStart contentIndex _ => s!"textStart({contentIndex})"
  | .textDelta contentIndex delta _ => s!"textDelta({contentIndex},{reprStr delta})"
  | .textEnd contentIndex content _ => s!"textEnd({contentIndex},{reprStr content})"
  | .thinkingStart contentIndex _ => s!"thinkingStart({contentIndex})"
  | .thinkingDelta contentIndex delta _ => s!"thinkingDelta({contentIndex},{reprStr delta})"
  | .thinkingEnd contentIndex content _ => s!"thinkingEnd({contentIndex},{reprStr content})"
  | .imageEnd contentIndex _ _ => s!"imageEnd({contentIndex})"
  | .toolCallStart contentIndex _ => s!"toolCallStart({contentIndex})"
  | .toolCallDelta contentIndex delta _ => s!"toolCallDelta({contentIndex},{reprStr delta})"
  | .toolCallEnd contentIndex toolCall _ => s!"toolCallEnd({contentIndex},{reprStr toolCall.id})"
  | .done _ message =>
      s!"done({encodeFrame (.message_end (.assistant message) none)})"
  | .error _ error =>
      s!"error({encodeFrame (.message_end (.assistant error) none)})"

private def assembledStr : Option AssistantMessage → String
  | some assembled =>
      s!"some({encodeFrame (.message_end (.assistant assembled) none)})"
  | none => "none"

private def outcomeStr : EngineOutcome → String
  | .correlatedResponse id command response =>
      s!"correlatedResponse({id},{command},{encodeFrame response})"
  | .promptCompleted id completion => s!"promptCompleted({id},{completionStr completion})"
  | .promptNotAccepted id error code =>
      s!"promptNotAccepted({id},{reprStr error},{reprStr code})"
  | .stalePromptCompletion id completion =>
      s!"stalePromptCompletion({id},{completionStr completion})"
  | .uncorrelatedFrame frame => s!"uncorrelatedFrame({encodeFrame frame})"
  | .yielded => "yielded"
  | .settled => "settled"
  | .messageDelivered messageId message =>
      s!"messageDelivered({reprStr messageId},{encodeFrame (.message_end message messageId)})"
  | .messageMismatch messageId assembled =>
      s!"messageMismatch({reprStr messageId},{encodeFrame (.message_end (.assistant assembled) messageId)})"
  | .messageDelta messageId event =>
      s!"messageDelta({reprStr messageId},{assistantEventStr event})"
  | .tier3Event _ _ => "tier3Event"

private def outcomesStr (outcomes : List EngineOutcome) : String :=
  outcomes.foldl (fun acc o => acc ++ outcomeStr o ++ "; ") ""

private def progressStr : PromptProgress → String
  | .awaitingResult => "awaitingResult"
  | .completed => "completed"

private def promptTableStr (entries : List (String × PromptProgress)) : String :=
  entries.foldl (fun acc (id, progress) => acc ++ s!"({id},{progressStr progress}) ") ""

private def stateStr (state : EngineState) : String :=
  s!"pendingCommands={reprStr state.pendingCommands} pendingPrompts={promptTableStr state.pendingPrompts} nextId={state.nextId} settled={state.settled}"

private def hasPromptCompleted : List EngineOutcome → Bool
  | [] => false
  | .promptCompleted _ _ :: _ => true
  | _ :: rest => hasPromptCompleted rest

private def submitOkOr (failures : Nat) (name : String) (state : EngineState)
    (request : EngineRequest) : IO (Nat × Frame × EngineState) := do
  match Engine.submit state request with
  | .ok (frame, next) => pure (failures, frame, next)
  | .error err =>
      let f ← check failures name false s!"expected ok, got error {reprStr err}"
      pure (f, Frame.abort none, state)

private def stepOkOr (failures : Nat) (name : String) (state : EngineState)
    (frame : Frame) : IO (Nat × EngineStep) := do
  match Engine.step state frame with
  | .ok step => pure (failures, step)
  | .error err =>
      let f ← check failures name false s!"expected ok, got error {reprStr err}"
      pure (f, { outcomes := [], replies := [], state := state })

private def expectOutcomes (failures : Nat) (name : String) (step : EngineStep)
    (expected : List EngineOutcome) : IO Nat :=
  check failures name (step.outcomes == expected)
    s!"outcomes={outcomesStr step.outcomes} expected={outcomesStr expected}"

private def expectInvalidMetadata (failures : Nat) (name : String)
    (res : Except EngineError EngineStep) : IO Nat := do
  match res with
  | .error (.chunk (.invalidMetadata detail)) =>
      check failures name (detail != "") "empty detail"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok step =>
      check failures name false
        s!"expected invalidMetadata, got ok outcomes={outcomesStr step.outcomes}"

private def expectSequenceInterrupted (failures : Nat) (name : String)
    (res : Except EngineError EngineStep) : IO Nat := do
  match res with
  | .error (.chunk (.sequenceInterrupted detail)) =>
      check failures name (detail != "") "empty detail"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok step =>
      check failures name false
        s!"expected sequenceInterrupted, got ok outcomes={outcomesStr step.outcomes}"

private def expectMalformedJson (failures : Nat) (name : String)
    (res : Except EngineError EngineStep) : IO Nat := do
  match res with
  | .error (.wire (.malformedJson detail)) =>
      check failures name (detail != "") "empty detail"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok step =>
      check failures name false
        s!"expected malformedJson, got ok outcomes={outcomesStr step.outcomes}"

private def stateStrE3 (state : EngineState) : String :=
  s!"{stateStr state} negotiated={state.negotiated} supportsBashExcludeFromContext={state.supportsBashExcludeFromContext} maxFrameBytes={state.maxFrameBytes} maxReassembledBytes={state.assembler.maxReassembledBytes}"

private def expectError (failures : Nat) (name : String)
    (res : Except EngineError EngineStep) (expected : EngineError) : IO Nat := do
  match res with
  | .error err =>
      check failures name (err == expected)
        s!"error={reprStr err} expected={reprStr expected}"
  | .ok step =>
      check failures name false
        s!"expected error {reprStr expected}, got ok outcomes={outcomesStr step.outcomes} replies={reprStr (step.replies.map encodeFrame)}"

private def decodeFixtureLines (name : String) : List String → IO (List Frame)
  | [] => pure []
  | line :: rest => do
      match decodeFrame defaultMaxFrameBytes (String.toUTF8 line) with
      | .ok frame => do
          let frames ← decodeFixtureLines name rest
          pure (frame :: frames)
      | .error err => throw (IO.userError s!"fixture {name} decode failed: {reprStr err}")

private def loadFrames (name : String) : IO (List Frame) := do
  let text ← readText name
  decodeFixtureLines name (text.splitOn "\n" |>.filter (fun line => !line.isEmpty))

private def stepFrames (failures : Nat) (name : String) (state : EngineState)
    (frames : List Frame) : IO (Nat × EngineState × List EngineOutcome × List Frame) :=
  match frames with
  | [] => pure (failures, state, [], [])
  | frame :: rest => do
      let r ← stepOkOr failures s!"{name} step ok" state frame
      let failures := r.1
      let step := r.2
      let r' ← stepFrames failures name step.state rest
      pure (r'.1, r'.2.1, step.outcomes ++ r'.2.2.1, step.replies ++ r'.2.2.2)

private def pureAssembly (frames : List Frame) (messageId : Option String) :
    Option AssistantMessage :=
  let applied :=
    frames.foldl (fun acc frame =>
      match frame with
      | .message_update _ event id => acc.apply id event
      | _ => acc) AssistantMessageAccumulator.new
  applied.assemble? messageId

private def streamUsage (output : Int) : Usage :=
  { input := 0
    output := output
    cacheRead := 0
    cacheWrite := 0
    totalTokens := 0
    contextTokens := none
    premiumRequests := none
    reasoningTokens := none
    orchestration := none
    cttl := none
    server := none
    credits := none
    aiu := none
    aiuMissing := none
    tokensMissing := none
    cost :=
      { input := 0.0
        output := 0.0
        cacheRead := 0.0
        cacheWrite := 0.0
        total := 0.0 } }

private def streamMessage (text : String) (usageOutput : Int)
    (completedAt : Option Float) : AssistantMessage :=
  { content := [.text { text := text, textSignature := some "sig-text" }]
    api := "anthropic-messages"
    provider := "p1"
    model := "m1"
    responseId := none
    upstreamProvider := none
    upstreamModel := none
    usage := streamUsage usageOutput
    stopReason := .stop
    errorMessage := none
    errorStatus := none
    errorId := none
    providerPayload := none
    timestamp := 10.0
    duration := some 5.0
    ttft := some 1.0
    completedAt := completedAt }

private def updateEvents : List Frame → List AssistantMessageEvent
  | [] => []
  | .message_update _ event _ :: rest => event :: updateEvents rest
  | _ :: rest => updateEvents rest

private def faithfulStreamEvents (first second : String) : List AssistantMessageEvent :=
  let partialStart := streamMessage "" 0 none
  let partialFirst := streamMessage first 0 none
  let partialFull := streamMessage (first ++ second) 0 none
  [ .textStart 0 partialStart,
    .textDelta 0 first partialFirst,
    .textDelta 0 second partialFull,
    .textEnd 0 (first ++ second) partialFull ]

private def firstDelivered : List EngineOutcome →
    Option (Option String × AgentMessage)
  | [] => none
  | .messageDelivered messageId message :: _ => some (messageId, message)
  | _ :: rest => firstDelivered rest

private def firstMismatch : List EngineOutcome →
    Option (Option String × AssistantMessage)
  | [] => none
  | .messageMismatch messageId assembled :: _ => some (messageId, assembled)
  | _ :: rest => firstMismatch rest

private def checkDivergence (failures : Nat) (label fixture : String)
    (endMessage assembledMessage : AssistantMessage) : IO Nat := do
  let frames ← loadFrames fixture
  let mut failures := failures
  failures ← check failures s!"{label} fixture has six frames"
    (frames.length == 6) s!"got {frames.length}"
  let r ← stepFrames failures label EngineState.new frames
  failures := r.1
  let state := r.2.1
  let outcomes := r.2.2.1
  let replies := r.2.2.2
  failures ← check failures s!"{label} emits no replies"
    (replies == [])
    s!"replies={reprStr (replies.map encodeFrame)}"
  let expectedEvents := faithfulStreamEvents "hello" " world"
  failures ← check failures
    s!"{label} fixture update events equal the typed text event sequence"
    (updateEvents frames == expectedEvents)
    s!"events={reprStr ((updateEvents frames).map assistantEventStr)} expected={reprStr (expectedEvents.map assistantEventStr)}"
  failures ← expectOutcomes failures
    s!"{label} emits four raw deltas then delivered then mismatch with frame and assembly operands"
    { outcomes := outcomes, replies := replies, state := state }
    ((expectedEvents.map
        (fun event => EngineOutcome.messageDelta (some "msg-1") event)) ++
      [.messageDelivered (some "msg-1") (.assistant endMessage),
       .messageMismatch (some "msg-1") assembledMessage])
  let mismatch : Option (Option String × AssistantMessage) :=
    firstMismatch outcomes
  match mismatch, pureAssembly frames (some "msg-1") with
  | some (mid, assembled), some pure =>
      failures ← check failures
        s!"{label} mismatch payload is unmasked pure assembly with frame messageId"
        (mid == some "msg-1" && assembled == pure &&
          assembled == assembledMessage && assembled.completedAt == none)
        s!"outcomes={outcomesStr outcomes} assembly={outcomeStr (.messageDelivered (some "msg-1") (.assistant assembled))} pure={outcomeStr (.messageDelivered (some "msg-1") (.assistant pure))}"
  | _, _ =>
      failures ← check failures
        s!"{label} mismatch payload is unmasked pure assembly with frame messageId"
        false s!"outcomes={outcomesStr outcomes}"
  failures ← check failures s!"{label} final state returns fresh"
    (state == EngineState.new &&
      state.messageAssembly.assemble? (some "msg-1") == none)
    (stateStrE3 state)
  pure failures

private def runE4 : IO Nat := do
  let mut failures := 0
  let completedMessage : AssistantMessage :=
    streamMessage "hello world" 0 (some 20.0)
  let assembledMessage : AssistantMessage :=
    streamMessage "hello world" 0 none

  -- EN17: faithful stream with end-only completedAt delivers without a mismatch.
  let frames17 ← loadFrames "message_stream_completed.jsonl"
  failures ← check failures "EN17 completed stream fixture has six frames"
    (frames17.length == 6) s!"got {frames17.length}"
  let r ← stepFrames failures "EN17 completed stream" EngineState.new frames17
  failures := r.1
  let state17 := r.2.1
  let outcomes17 := r.2.2.1
  let replies17 := r.2.2.2
  failures ← check failures "EN17 completed stream emits no replies"
    (replies17 == []) s!"replies={reprStr (replies17.map encodeFrame)}"
  let expectedEvents17 := faithfulStreamEvents "hello" " world"
  failures ← check failures
    "EN17 fixture update events equal the typed text event sequence"
    (updateEvents frames17 == expectedEvents17)
    s!"events={reprStr ((updateEvents frames17).map assistantEventStr)} expected={reprStr (expectedEvents17.map assistantEventStr)}"
  failures ← expectOutcomes failures
    "EN17 faithful stream emits four raw deltas then messageDelivered with no mismatch"
    { outcomes := outcomes17, replies := replies17, state := state17 }
    ((expectedEvents17.map
        (fun event => EngineOutcome.messageDelta (some "msg-1") event)) ++
      [.messageDelivered (some "msg-1") (.assistant completedMessage)])
  let delivered17 : Option AssistantMessage :=
    match firstDelivered outcomes17 with
    | some (some "msg-1", .assistant message) => some message
    | _ => none
  failures ← check failures
    "EN17 delivered message equals expected and carries completedAt 20"
    (match delivered17 with
     | some message =>
         message == completedMessage && message.completedAt == some 20.0
     | none => false)
    s!"outcomes={outcomesStr outcomes17}"
  match pureAssembly frames17 (some "msg-1") with
  | none =>
      failures ← check failures "EN17 pure assembly carries no completedAt" false
        "no assembled message for msg-1"
      failures ← check failures
        "EN17 pure assembly equals delivered message modulo completedAt" false
        "no assembled message for msg-1"
  | some assembled =>
      failures ← check failures "EN17 pure assembly carries no completedAt"
        (assembled.completedAt == none)
        s!"assembly={outcomeStr (.messageDelivered (some "msg-1") (.assistant assembled))}"
      failures ← check failures
        "EN17 pure assembly equals delivered message modulo completedAt"
        (match delivered17 with
         | some delivered => assembled == { delivered with completedAt := none }
         | none => false)
        s!"outcomes={outcomesStr outcomes17} assembly={outcomeStr (.messageDelivered (some "msg-1") (.assistant assembled))}"
  failures ← check failures
    "EN17 final state returns fresh with msg-1 assembly absent"
    (state17 == EngineState.new &&
      state17.messageAssembly.assemble? (some "msg-1") == none)
    (stateStrE3 state17)

  -- EN18: genuine divergence outside the end-only stamp still fires.
  failures ← checkDivergence failures "EN18(a) content divergence"
    "message_stream_divergent_content.jsonl"
    (streamMessage "goodbye world" 0 (some 20.0))
    assembledMessage
  failures ← checkDivergence failures "EN18(b) usage divergence"
    "message_stream_divergent_usage.jsonl"
    (streamMessage "hello world" 30 (some 20.0))
    assembledMessage

  -- EN19: raw delta sequence over the faithful completed stream.
  let frames19 ← loadFrames "message_stream_completed.jsonl"
  failures ← check failures "EN19 completed stream fixture has six frames"
    (frames19.length == 6) s!"got {frames19.length}"
  let expectedEvents19 := faithfulStreamEvents "hello" " world"
  failures ← check failures
    "EN19 fixture update events equal the typed text event sequence"
    (updateEvents frames19 == expectedEvents19)
    s!"events={reprStr ((updateEvents frames19).map assistantEventStr)} expected={reprStr (expectedEvents19.map assistantEventStr)}"
  let r ← stepFrames failures "EN19 completed stream" EngineState.new frames19
  failures := r.1
  let state19 := r.2.1
  let outcomes19 := r.2.2.1
  let replies19 := r.2.2.2
  failures ← check failures "EN19 completed stream emits no replies"
    (replies19 == [])
    s!"replies={reprStr (replies19.map encodeFrame)}"
  failures ← expectOutcomes failures
    "EN19 faithful stream emits four raw deltas before messageDelivered"
    { outcomes := outcomes19, replies := replies19, state := state19 }
    ((expectedEvents19.map
        (fun event => EngineOutcome.messageDelta (some "msg-1") event)) ++
      [.messageDelivered (some "msg-1") (.assistant completedMessage)])
  failures ← check failures "EN19 final state returns fresh"
    (state19 == EngineState.new)
    (stateStrE3 state19)

  -- EN20: orphan thinking and tool-call deltas pass through with their exact event.
  let thinkingPartial : AssistantMessage :=
    { streamMessage "" 0 none with
      content :=
        [ .thinking { thinking := "", thinkingSignature := none, itemId := none,
                      narration := none } ] }
  let thinkingEvent : AssistantMessageEvent :=
    .thinkingDelta 0 "think" thinkingPartial
  let thinkingFrame : Frame :=
    .message_update (.assistant thinkingPartial) thinkingEvent none
  let r ← stepOkOr failures "EN20 orphan thinking delta step ok"
    EngineState.new thinkingFrame
  failures := r.1
  let thinkingStep := r.2
  failures ← expectOutcomes failures
    "EN20 orphan thinking delta emits exactly one messageDelta none with exact event"
    thinkingStep [.messageDelta none thinkingEvent]
  failures ← check failures "EN20 orphan thinking delta emits no reply"
    (thinkingStep.replies == [])
    s!"replies={reprStr (thinkingStep.replies.map encodeFrame)}"
  let expectedThinkingAcc :=
    AssistantMessageAccumulator.new.apply none thinkingEvent
  failures ← check failures "EN20 orphan thinking delta applies assembly"
    (thinkingStep.state.messageAssembly == expectedThinkingAcc &&
      expectedThinkingAcc.assemble? none != none)
    s!"assembly={assembledStr (thinkingStep.state.messageAssembly.assemble? none)}"
  let toolCall : ToolCall :=
    { id := "call-1",
      name := "bash",
      arguments := Lean.Json.mkObj [("command", Lean.Json.str "ls")],
      thoughtSignature := none,
      intent := none,
      rawBlock := none,
      customWireName := none,
      providerMetadata := none }
  let toolPartial : AssistantMessage :=
    { streamMessage "" 0 none with content := [.toolCall toolCall] }
  let toolEvent : AssistantMessageEvent :=
    .toolCallDelta 0 "{\"command\":\"ls\"}" toolPartial
  let toolFrame : Frame :=
    .message_update (.assistant toolPartial) toolEvent none
  let r ← stepOkOr failures "EN20 orphan toolcall delta step ok"
    EngineState.new toolFrame
  failures := r.1
  let toolStep := r.2
  failures ← expectOutcomes failures
    "EN20 orphan toolcall delta emits exactly one messageDelta none with exact event"
    toolStep [.messageDelta none toolEvent]
  failures ← check failures "EN20 orphan toolcall delta emits no reply"
    (toolStep.replies == [])
    s!"replies={reprStr (toolStep.replies.map encodeFrame)}"
  let expectedToolAcc :=
    AssistantMessageAccumulator.new.apply none toolEvent
  failures ← check failures "EN20 orphan toolcall delta applies assembly"
    (toolStep.state.messageAssembly == expectedToolAcc &&
      expectedToolAcc.assemble? none != none)
    s!"assembly={assembledStr (toolStep.state.messageAssembly.assemble? none)}"
  pure failures

private def withMessageId (messageId : Option String) : Frame → Frame
  | .message_start message _ => .message_start message messageId
  | .message_update message event _ => .message_update message event messageId
  | .message_end message _ => .message_end message messageId
  | frame => frame

private def lookupDetails : Lean.Json :=
  let item (id : String) (first last : Int) : Lean.Json :=
    Lean.Json.mkObj
      [("id", .str id), ("span", .arr #[Lean.toJson first, Lean.toJson last])]
  Lean.Json.mkObj [("items", .arr #[item "a" 0 4, item "b" 6 9]), ("next", .null)]

private def lookupResult : ToolResultMessage :=
  { toolCallId := "call-1"
    toolName := "lookup"
    content := [.text { text := "found 2 items", textSignature := none }]
    details := some lookupDetails
    isError := false
    attribution := none
    prunedAt := none
    useless := none
    noop := none
    timestamp := 30.0 }

private def runE7 : IO Nat := do
  let mut failures := 0
  let assistantFrames ← loadFrames "message_stream_completed.jsonl"
  let toolFrames ← loadFrames "tool_result_message.jsonl"
  let completedMessage : AssistantMessage :=
    streamMessage "hello world" 0 (some 20.0)
  let deltas (messageId : Option String) : List EngineOutcome :=
    (faithfulStreamEvents "hello" " world").map (.messageDelta messageId)

  -- EN29: a tool result is delivered once, between the assistant messages around it.
  let r ← stepFrames failures "EN29 tool loop" EngineState.new
    (assistantFrames ++ toolFrames ++
      assistantFrames.map (withMessageId (some "msg-3")))
  failures := r.1
  let step29 : EngineStep :=
    { outcomes := r.2.2.1, replies := r.2.2.2, state := r.2.1 }
  failures ← expectOutcomes failures
    "EN29 tool result with details is delivered once between assistant messages"
    step29
    (deltas (some "msg-1") ++
      [.messageDelivered (some "msg-1") (.assistant completedMessage),
       .messageDelivered (some "msg-2") (.toolResult lookupResult)] ++
      deltas (some "msg-3") ++
      [.messageDelivered (some "msg-3") (.assistant completedMessage)])
  failures ← check failures "EN29 emits no replies and leaves a fresh state"
    (step29.replies == [] && step29.state == EngineState.new)
    (stateStrE3 step29.state)

  -- EN30: a tool result sharing the absent messageId of an open assistant stream leaves
  -- that stream's assembly alone.
  let open30 := (assistantFrames.take 5).map (withMessageId none)
  let end30 := (assistantFrames.drop 5).map (withMessageId none)
  let r ← stepFrames failures "EN30 open assistant stream" EngineState.new open30
  failures := r.1
  let opened30 := r.2.1
  let r ← stepFrames failures "EN30 tool result" opened30
    (toolFrames.map (withMessageId none))
  failures := r.1
  let step30 : EngineStep :=
    { outcomes := r.2.2.1, replies := r.2.2.2, state := r.2.1 }
  failures ← expectOutcomes failures
    "EN30 tool result is delivered without a mismatch against the open stream"
    step30 [.messageDelivered none (.toolResult lookupResult)]
  failures ← check failures "EN30 tool result leaves the open assembly unchanged"
    (step30.replies == [] && step30.state == opened30 &&
      opened30.messageAssembly.assemble? none != none)
    s!"assembly={assembledStr (step30.state.messageAssembly.assemble? none)}"
  let r ← stepFrames failures "EN30 assistant end" step30.state end30
  failures := r.1
  failures ← expectOutcomes failures
    "EN30 interrupted assistant message still delivers without a mismatch"
    { outcomes := r.2.2.1, replies := r.2.2.2, state := r.2.1 }
    [.messageDelivered none (.assistant completedMessage)]

  -- EN31: only tool results are delivered without an in-flight assembly.
  let userMessage : AgentMessage :=
    .user
      { content := .text "ping"
        parentIrc := none
        synthetic := none
        steering := none
        liveSteered := none
        historyRewriteAt := none
        attribution := none
        providerPayload := none
        timestamp := 0.0 }
  let r ← stepFrames failures "EN31 user message" EngineState.new
    [.message_start userMessage (some "msg-1"), .message_end userMessage (some "msg-1")]
  failures := r.1
  let step31 : EngineStep :=
    { outcomes := r.2.2.1, replies := r.2.2.2, state := r.2.1 }
  failures ← expectOutcomes failures "EN31 user message emits no outcome" step31 []
  failures ← check failures "EN31 user message leaves a fresh state"
    (step31.replies == [] && step31.state == EngineState.new)
    (stateStrE3 step31.state)
  let r ← stepFrames failures "EN31 tool result without a start" EngineState.new
    (toolFrames.drop 1)
  failures := r.1
  failures ← expectOutcomes failures
    "EN31 tool result without a message_start is delivered"
    { outcomes := r.2.2.1, replies := r.2.2.2, state := r.2.1 }
    [.messageDelivered (some "msg-2") (.toolResult lookupResult)]
  pure failures

private def rawTypeMember? (raw : Lean.Json) : Option Lean.Json :=
  match raw with
  | .obj o => o.get? "type"
  | _ => none

private def checkTier3Kind (failures : Nat) (label fixture wireName : String)
    (kind : Tier3EventKind) : IO Nat := do
  let frame ← loadFrame fixture
  match frame with
  | .unknown_frame raw =>
      let failures ← check failures
        s!"{label} fixture decodes to unknown_frame with type member {wireName}"
        (rawTypeMember? raw == some (.str wireName))
        s!"raw={Lean.Json.compress raw}"
      let r ← stepOkOr failures s!"{label} step ok" EngineState.new frame
      let failures := r.1
      let step := r.2
      let failures ← expectOutcomes failures
        s!"{label} emits exactly one tier3Event naming {wireName} with the decoded raw payload"
        step [.tier3Event kind raw]
      check failures
        s!"{label} emits no replies and leaves the state unchanged"
        (step.replies == [] && step.state == EngineState.new)
        s!"replies={reprStr (step.replies.map encodeFrame)} state={stateStrE3 step.state}"
  | other =>
      check failures s!"{label} fixture decodes to unknown_frame" false
        s!"decoded={encodeFrame other}"

private def checkUnknownKindFixture (failures : Nat) : IO Nat := do
  let unknownFrame ← loadFrame "event_unknown_kind.jsonl"
  match unknownFrame with
  | .unknown_frame raw =>
      let failures ← check failures
        "EN28 unknown-kind fixture decodes to unknown_frame with type quantum_sync"
        (rawTypeMember? raw == some (.str "quantum_sync"))
        s!"raw={Lean.Json.compress raw}"
      let r ← stepOkOr failures "EN28 unknown-kind step ok" EngineState.new unknownFrame
      let failures := r.1
      let step := r.2
      let failures ← expectOutcomes failures
        "EN28 unknown kind emits no outcome" step []
      check failures
        "EN28 unknown kind emits no replies and leaves the state unchanged"
        (step.replies == [] && step.state == EngineState.new)
        s!"replies={reprStr (step.replies.map encodeFrame)} state={stateStrE3 step.state}"
  | other =>
      check failures "EN28 unknown-kind fixture decodes to unknown_frame" false
        s!"decoded={encodeFrame other}"

private def checkUnknownNonObject (failures : Nat) : IO Nat := do
  let nonObject := Frame.unknown_frame (.str "hello")
  let r ← stepOkOr failures "EN28 non-object unknown frame step ok" EngineState.new nonObject
  let failures := r.1
  let step := r.2
  let failures ← expectOutcomes failures
    "EN28 non-object unknown frame emits no outcome" step []
  check failures
    "EN28 non-object unknown frame emits no replies and leaves the state unchanged"
    (step.replies == [] && step.state == EngineState.new)
    s!"replies={reprStr (step.replies.map encodeFrame)} state={stateStrE3 step.state}"

private def runE6 : IO Nat := do
  -- EN21-EN27: each named tier-3 kind surfaces through the typed envelope.
  let f1 ← checkTier3Kind 0 "EN21" "event_model_changed.jsonl"
    "model_changed" .modelChanged
  let f2 ← checkTier3Kind f1 "EN22" "event_thinking_level_changed.jsonl"
    "thinking_level_changed" .thinkingLevelChanged
  let f3 ← checkTier3Kind f2 "EN23" "event_retry_fallback_applied.jsonl"
    "retry_fallback_applied" .retryFallbackApplied
  let f4 ← checkTier3Kind f3 "EN24" "event_retry_fallback_succeeded.jsonl"
    "retry_fallback_succeeded" .retryFallbackSucceeded
  let f5 ← checkTier3Kind f4 "EN25" "event_auto_retry_start.jsonl"
    "auto_retry_start" .autoRetryStart
  let f6 ← checkTier3Kind f5 "EN26" "event_auto_retry_end.jsonl"
    "auto_retry_end" .autoRetryEnd
  let f7 ← checkTier3Kind f6 "EN27" "event_extension_ui_request.jsonl"
    "extension_ui_request" .extensionUiRequest
  -- EN28: unknown kinds keep the no-outcome envelope.
  let f8 ← checkUnknownKindFixture f7
  checkUnknownNonObject f8

private def runE3 : IO Nat := do
  let mut failures := 0
  let readyV2Capability ← loadFrame "ready_v2_capability.jsonl"
  let readyV2NoCapability ← loadFrame "ready_v2_no_capability.jsonl"
  let readyV1Supported ← loadFrame "ready_v1_supported.jsonl"
  let readyV1ProtocolOnly ← loadFrame "ready_v1_protocol_only.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_2.jsonl"
  let bashResp1 ← loadFrame "response_bash_1.jsonl"

  -- EN12: negotiation emitted when ready advertises v2 with limits and capability.
  let fresh12 := EngineState.new
  let r ← stepOkOr failures "EN12 ready v2 step ok" fresh12 readyV2Capability
  failures := r.1
  let step12 := r.2
  failures ← expectOutcomes failures "EN12 ready v2 produces no outcomes" step12 []
  let expectedReply12 := Frame.negotiate_protocol (some "1") { protocolVersion := 2 }
  failures ← check failures
    "EN12 ready v2 replies exactly negotiate_protocol id 1 version 2"
    (step12.replies == [expectedReply12])
    s!"replies={reprStr (step12.replies.map encodeFrame)}"
  failures ← check failures "EN12 ready v2 records negotiation and capability"
    (step12.state.negotiated && step12.state.supportsBashExcludeFromContext)
    (stateStrE3 step12.state)
  failures ← check failures "EN12 ready v2 applies frame and reassembly limits"
    (step12.state.maxFrameBytes == 1048576 &&
      step12.state.assembler.maxReassembledBytes == 67108864)
    (stateStrE3 step12.state)
  failures ← check failures "EN12 ready v2 consumes next id and registers pending command"
    (step12.state.nextId == 2 &&
      step12.state.pendingCommands == [("1", "negotiate_protocol")])
    (stateStrE3 step12.state)

  -- EN13: negotiation refused against ready frames advertising only version 1.
  let fresh13 := EngineState.new
  let r ← submitOkOr failures "EN13 submit bash before refused readies" fresh13
    (.bash (bashParams "echo control"))
  failures := r.1
  let submittedFrame13 := r.2.1
  let state13 := r.2.2
  failures ← check failures "EN13 pre-ready bash submit renders id 1"
    (submittedFrame13 == Frame.bash (some "1") (bashParams "echo control"))
    s!"got {encodeFrame submittedFrame13}"
  failures ← expectError failures
    "EN13 ready advertising only supportedProtocolVersions [1] refused"
    (Engine.step state13 readyV1Supported) (.protocolUnsupported [1])
  failures ← expectError failures
    "EN13 ready carrying only protocolVersion 1 refused"
    (Engine.step state13 readyV1ProtocolOnly) (.protocolUnsupported [1])
  failures ← check failures "EN13 caller-kept state unchanged before affirmative control"
    (state13 ==
      { EngineState.new with
          nextId := 2
          pendingCommands := [("1", "bash")] })
    (stateStrE3 state13)
  let r ← stepOkOr failures "EN13 affirmative control response step ok" state13
    bashResp1
  failures := r.1
  let afterControl13 := r.2
  failures ← expectOutcomes failures
    "EN13 caller-kept state still correlates submitted bash response"
    afterControl13 [.correlatedResponse "1" "bash" bashResp1]

  -- EN14: duplicate ready after negotiation is refused, never a second negotiation.
  let fresh14 := EngineState.new
  let r ← stepOkOr failures "EN14 first ready negotiation step ok" fresh14
    readyV2Capability
  failures := r.1
  let negotiated14 := r.2
  let expectedNegotiated14 :=
    { EngineState.new with
        maxFrameBytes := 1048576
        nextId := 2
        pendingCommands := [("1", "negotiate_protocol")]
        negotiated := true
        supportsBashExcludeFromContext := true
        assembler := ChunkAssembler.new 67108864 }
  failures ← check failures "EN14 first ready reaches EN12 negotiated state"
    (negotiated14.state == expectedNegotiated14)
    (stateStrE3 negotiated14.state)
  failures ← expectError failures
    "EN14 second ready refused as duplicateReady with no reply or second negotiation"
    (Engine.step negotiated14.state readyV2Capability) .duplicateReady
  failures ← check failures
    "EN14 caller-kept negotiated state unchanged and counter not consumed"
    (negotiated14.state == expectedNegotiated14 &&
      negotiated14.state.nextId == 2 &&
      negotiated14.state.pendingCommands == [("1", "negotiate_protocol")])
    (stateStrE3 negotiated14.state)

  -- EN15: the negotiation response correlates and clears its pending entry.
  failures ← check failures "EN15 negotiate response fixture carries negotiateProtocol 2"
    (negotiateResp ==
      Frame.response (some "1") "negotiate_protocol" true
        (.negotiateProtocol 2) none none)
    s!"got {encodeFrame negotiateResp}"
  let fresh15 := EngineState.new
  let r ← stepOkOr failures "EN15 ready v2 step ok" fresh15 readyV2Capability
  failures := r.1
  let st15 := r.2.state
  let r ← stepOkOr failures "EN15 negotiation response step ok" st15 negotiateResp
  failures := r.1
  let step15 := r.2
  failures ← expectOutcomes failures
    "EN15 negotiation response correlates as negotiate_protocol"
    step15 [.correlatedResponse "1" "negotiate_protocol" negotiateResp]
  failures ← check failures "EN15 negotiation pending entry cleared"
    (step15.state.pendingCommands == [] && step15.state.negotiated == true)
    (stateStrE3 step15.state)

  -- EN16: capability-gated excludeFromContext withheld and rendered.
  let params16 : BashParams :=
    { command := "echo one", excludeFromContext := some true }
  let withheld16 : BashParams :=
    { command := "echo one", excludeFromContext := none }
  let fresh16a := EngineState.new
  let r ← submitOkOr failures "EN16 before ready submit bash step ok" fresh16a
    (.bash params16)
  failures := r.1
  let frame16a := r.2.1
  let state16a := r.2.2
  failures ← check failures "EN16 before ready withholds excludeFromContext as none"
    (frame16a == Frame.bash (some "1") withheld16)
    s!"got {encodeFrame frame16a}"
  failures ← check failures "EN16 before ready still sends and registers bash entry"
    (state16a.pendingCommands == [("1", "bash")] && state16a.nextId == 2)
    (stateStrE3 state16a)
  let fresh16b := EngineState.new
  let r ← stepOkOr failures "EN16 ready v2 without capability step ok" fresh16b
    readyV2NoCapability
  failures := r.1
  let afterReady16b := r.2
  failures ← check failures "EN16 ready v2 without capability negotiates under id 1"
    (afterReady16b.replies ==
        [Frame.negotiate_protocol (some "1") { protocolVersion := 2 }] &&
      afterReady16b.state.supportsBashExcludeFromContext == false)
    s!"replies={reprStr (afterReady16b.replies.map encodeFrame)} {stateStrE3 afterReady16b.state}"
  let r ← submitOkOr failures "EN16 after no-capability ready submit bash step ok"
    afterReady16b.state (.bash params16)
  failures := r.1
  let frame16b := r.2.1
  let state16b := r.2.2
  failures ← check failures
    "EN16 after no-capability ready withholds field and assigns id 2 after negotiation"
    (frame16b == Frame.bash (some "2") withheld16)
    s!"got {encodeFrame frame16b}"
  failures ← check failures "EN16 no-capability submit registers bash entry id 2"
    (state16b.pendingCommands ==
        [("1", "negotiate_protocol"), ("2", "bash")] &&
      state16b.nextId == 3)
    (stateStrE3 state16b)
  let fresh16c := EngineState.new
  let r ← stepOkOr failures "EN16 ready v2 with capability step ok" fresh16c
    readyV2Capability
  failures := r.1
  let afterReady16c := r.2
  let r ← submitOkOr failures "EN16 after capability ready submit bash step ok"
    afterReady16c.state (.bash params16)
  failures := r.1
  let frame16c := r.2.1
  let state16c := r.2.2
  failures ← check failures
    "EN16 capability-advertising ready renders excludeFromContext some true verbatim"
    (frame16c == Frame.bash (some "2") params16)
    s!"got {encodeFrame frame16c}"
  failures ← check failures "EN16 capability-advertising submit registers bash entry id 2"
    (state16c.pendingCommands ==
        [("1", "negotiate_protocol"), ("2", "bash")] &&
      state16c.nextId == 3)
    (stateStrE3 state16c)
  let noneParams16 : BashParams :=
    { command := "echo two", excludeFromContext := none }
  let r ← submitOkOr failures "EN16 capability ready caller-supplied none submit ok"
    state16c (.bash noneParams16)
  failures := r.1
  let frame16d := r.2.1
  failures ← check failures
    "EN16 caller-supplied none renders none and is never invented to some"
    (frame16d == Frame.bash (some "3") noneParams16)
    s!"got {encodeFrame frame16d}"
  pure failures

private def run : IO UInt32 := do
  let mut failures := 0

  let bashResp1 ← loadFrame "response_bash_1.jsonl"
  let bashResp2 ← loadFrame "response_bash_2.jsonl"
  let bashResp3 ← loadFrame "response_bash_3.jsonl"
  let respNoId ← loadFrame "response_uncorrelated_no_id.jsonl"
  let respId9 ← loadFrame "response_uncorrelated_id_9.jsonl"
  let promptAckTrue ← loadFrame "response_prompt_ack_true_1.jsonl"
  let promptResultCompleted ← loadFrame "prompt_result_completed_1.jsonl"
  let promptAckFalse ← loadFrame "response_prompt_ack_false_1.jsonl"
  let promptResultAborted ← loadFrame "prompt_result_aborted_1.jsonl"
  let promptFailure ← loadFrame "response_prompt_failure_1.jsonl"
  let chunkResp0 ← loadFrame "chunk_response_0.jsonl"
  let chunkResp1 ← loadFrame "chunk_response_1.jsonl"
  let chunkResp2 ← loadFrame "chunk_response_2.jsonl"
  let chunkMalformed ← loadFrame "chunk_malformed_metadata.jsonl"
  let chunkBadJson0 ← loadFrame "chunk_invalid_json_0.jsonl"
  let chunkBadJson1 ← loadFrame "chunk_invalid_json_1.jsonl"
  let agentEndYielded ← loadFrame "agent_end_yielded.jsonl"
  let agentEndNotYieldedNone ← loadFrame "agent_end_not_yielded_none.jsonl"
  let agentEndNotYieldedFalse ← loadFrame "agent_end_not_yielded_false.jsonl"
  let agentStart ← loadFrame "agent_start.jsonl"
  let turnStart ← loadFrame "turn_start.jsonl"
  let turnEnd ← loadFrame "turn_end.jsonl"
  let sessionSettled ← loadFrame "session_settled.jsonl"
  let promptResultCompletedSettled ← loadFrame "prompt_result_completed_settled_1.jsonl"
  let promptResultUncorrelatedSettled ←
    loadFrame "prompt_result_uncorrelated_settled_9.jsonl"
  let promptResultAbortedSettled ← loadFrame "prompt_result_aborted_settled_1.jsonl"

  -- EN1: out-of-order correlation by id, binding id, registered command, and frame.
  let fresh1 := EngineState.new
  let p1 := bashParams "echo one"
  let p2 := bashParams "echo two"
  let p3 := bashParams "echo three"
  let r ← submitOkOr failures "EN1 submit bash 1" fresh1 (.bash p1)
  failures := r.1
  let frame1 := r.2.1
  let st1 := r.2.2
  failures ← check failures "EN1 submit bash 1 renders id 1"
    (frame1 == Frame.bash (some "1") p1) s!"got {encodeFrame frame1}"
  let r ← submitOkOr failures "EN1 submit bash 2" st1 (.bash p2)
  failures := r.1
  let frame2 := r.2.1
  let st2 := r.2.2
  failures ← check failures "EN1 submit bash 2 renders id 2"
    (frame2 == Frame.bash (some "2") p2) s!"got {encodeFrame frame2}"
  let r ← submitOkOr failures "EN1 submit bash 3" st2 (.bash p3)
  failures := r.1
  let frame3 := r.2.1
  let st3 := r.2.2
  failures ← check failures "EN1 submit bash 3 renders id 3"
    (frame3 == Frame.bash (some "3") p3) s!"got {encodeFrame frame3}"
  let r ← stepOkOr failures "EN1 response 3 step ok" st3 bashResp3
  failures := r.1
  let after3 := r.2
  failures ← expectOutcomes failures "EN1 response id 3 correlates out of order"
    after3 [.correlatedResponse "3" "bash" bashResp3]
  let r ← stepOkOr failures "EN1 response 1 step ok" after3.state bashResp1
  failures := r.1
  let after1 := r.2
  failures ← expectOutcomes failures "EN1 response id 1 correlates out of order"
    after1 [.correlatedResponse "1" "bash" bashResp1]
  let r ← stepOkOr failures "EN1 response 2 step ok" after1.state bashResp2
  failures := r.1
  let after2 := r.2
  failures ← expectOutcomes failures "EN1 response id 2 correlates out of order"
    after2 [.correlatedResponse "2" "bash" bashResp2]
  failures ← check failures "EN1 final pendingCommands empty and nextId is 4"
    (after2.state.pendingCommands == [] && after2.state.nextId == 4)
    (stateStr after2.state)

  -- EN2: uncorrelated responses, with an affirmative control in the same run.
  let fresh2 := EngineState.new
  let r ← stepOkOr failures "EN2 response without id step ok" fresh2 respNoId
  failures := r.1
  let noIdStep := r.2
  failures ← expectOutcomes failures "EN2 response without id is uncorrelated"
    noIdStep [.uncorrelatedFrame respNoId]
  failures ← check failures "EN2 response without id replies empty and state unchanged"
    (noIdStep.replies == [] && noIdStep.state == fresh2)
    s!"replies={noIdStep.replies.length} state={stateStr noIdStep.state}"
  let r ← stepOkOr failures "EN2 response unknown id step ok" fresh2 respId9
  failures := r.1
  let unknownStep := r.2
  failures ← expectOutcomes failures "EN2 response unknown id is uncorrelated"
    unknownStep [.uncorrelatedFrame respId9]
  failures ← check failures "EN2 response unknown id replies empty and state unchanged"
    (unknownStep.replies == [] && unknownStep.state == fresh2)
    s!"replies={unknownStep.replies.length} state={stateStr unknownStep.state}"
  let r ← submitOkOr failures "EN2 affirmative control submit bash" fresh2
    (.bash (bashParams "echo control"))
  failures := r.1
  let controlFrame := r.2.1
  let controlState := r.2.2
  failures ← check failures "EN2 affirmative control submit renders id 1"
    (controlFrame == Frame.bash (some "1") (bashParams "echo control"))
    s!"got {encodeFrame controlFrame}"
  let r ← stepOkOr failures "EN2 affirmative control response step ok" controlState bashResp1
  failures := r.1
  let controlStep := r.2
  failures ← expectOutcomes failures "EN2 affirmative control response correlates"
    controlStep [.correlatedResponse "1" "bash" bashResp1]

  -- EN3: exactly-once prompt completion via prompt_result across interleaving.
  let fresh3 := EngineState.new
  let prompt3 := promptParams "hello"
  let bash3 := bashParams "echo two"
  let r ← submitOkOr failures "EN3 submit prompt 1" fresh3 (.prompt prompt3)
  failures := r.1
  let promptFrame := r.2.1
  let stPrompt := r.2.2
  failures ← check failures "EN3 prompt submit renders frame id 1"
    (promptFrame == Frame.prompt (some "1") prompt3) s!"got {encodeFrame promptFrame}"
  let r ← submitOkOr failures "EN3 submit bash 2" stPrompt (.bash bash3)
  failures := r.1
  let bashFrame := r.2.1
  let stPromptBash := r.2.2
  failures ← check failures "EN3 bash submit renders frame id 2"
    (bashFrame == Frame.bash (some "2") bash3) s!"got {encodeFrame bashFrame}"
  let r ← stepOkOr failures "EN3 bash response 2 step ok" stPromptBash bashResp2
  failures := r.1
  let afterBashResp := r.2
  failures ← expectOutcomes failures "EN3 response id 2 correlates while prompt pending"
    afterBashResp [.correlatedResponse "2" "bash" bashResp2]
  let r ← stepOkOr failures "EN3 prompt ack true step ok" afterBashResp.state promptAckTrue
  failures := r.1
  let afterAck := r.2
  failures ← expectOutcomes failures "EN3 prompt ack agentInvoked true keeps awaiting"
    afterAck [.correlatedResponse "1" "prompt" promptAckTrue]
  failures ← check failures "EN3 prompt remains awaiting result after ack true"
    (afterAck.state.pendingPrompts ==
      ([("1", PromptProgress.awaitingResult)] : List (String × PromptProgress)))
    (stateStr afterAck.state)
  let r ← stepOkOr failures "EN3 first prompt_result step ok" afterAck.state
    promptResultCompleted
  failures := r.1
  let afterResult := r.2
  failures ← expectOutcomes failures "EN3 prompt_result completes prompt exactly once"
    afterResult [.promptCompleted "1" (.result true .completed none)]
  let r ← stepOkOr failures "EN3 second prompt_result step ok" afterResult.state
    promptResultCompleted
  failures := r.1
  let afterSecondResult := r.2
  failures ← expectOutcomes failures "EN3 second prompt_result is stale completion"
    afterSecondResult [.stalePromptCompletion "1" (.result true .completed none)]
  failures ← check failures "EN3 final pendingPrompts completed and pendingCommands empty"
    (afterSecondResult.state.pendingPrompts ==
        ([("1", PromptProgress.completed)] : List (String × PromptProgress)) &&
      afterSecondResult.state.pendingCommands == [])
    (stateStr afterSecondResult.state)

  -- EN4: exactly-once completion via the local promptAck.
  let fresh4 := EngineState.new
  let prompt4 := promptParams "hello"
  let r ← submitOkOr failures "EN4 submit prompt 1" fresh4 (.prompt prompt4)
  failures := r.1
  let promptFrame4 := r.2.1
  let stPrompt4 := r.2.2
  failures ← check failures "EN4 prompt submit renders frame id 1"
    (promptFrame4 == Frame.prompt (some "1") prompt4) s!"got {encodeFrame promptFrame4}"
  let r ← stepOkOr failures "EN4 local ack response step ok" stPrompt4 promptAckFalse
  failures := r.1
  let afterLocalAck := r.2
  failures ← expectOutcomes failures "EN4 local ack completes prompt after correlated response"
    afterLocalAck
    [.correlatedResponse "1" "prompt" promptAckFalse,
     .promptCompleted "1" (.localAck { agentInvoked := some false })]
  failures ← check failures "EN4 entry marked completed and pendingCommands empty"
    (afterLocalAck.state.pendingPrompts ==
        ([("1", PromptProgress.completed)] : List (String × PromptProgress)) &&
      afterLocalAck.state.pendingCommands == [])
    (stateStr afterLocalAck.state)
  let r ← stepOkOr failures "EN4 later aborted prompt_result step ok" afterLocalAck.state
    promptResultAborted
  failures := r.1
  let afterAborted := r.2
  failures ← expectOutcomes failures "EN4 later prompt_result is stale after local ack"
    afterAborted [.stalePromptCompletion "1" (.result true .aborted none)]

  -- EN5: a failed prompt response drops the entry and emits no completion.
  let fresh5 := EngineState.new
  let prompt5 := promptParams "hello"
  let r ← submitOkOr failures "EN5 submit prompt 1" fresh5 (.prompt prompt5)
  failures := r.1
  let stPrompt5 := r.2.2
  let r ← stepOkOr failures "EN5 failure response step ok" stPrompt5 promptFailure
  failures := r.1
  let afterFailure := r.2
  failures ← expectOutcomes failures "EN5 failure reports promptNotAccepted"
    afterFailure
    [.correlatedResponse "1" "prompt" promptFailure,
     .promptNotAccepted "1" (some "boom") (some "E-X")]
  failures ← check failures "EN5 failed prompt entry dropped"
    (afterFailure.state.pendingPrompts == [] && afterFailure.state.pendingCommands == [])
    (stateStr afterFailure.state)
  let r ← stepOkOr failures "EN5 later prompt_result step ok" afterFailure.state
    promptResultCompleted
  failures := r.1
  let afterDroppedResult := r.2
  failures ← expectOutcomes failures "EN5 later prompt_result is uncorrelated"
    afterDroppedResult [.uncorrelatedFrame promptResultCompleted]
  failures ← check failures "EN5 no promptCompleted emitted anywhere"
    (!hasPromptCompleted (afterFailure.outcomes ++ afterDroppedResult.outcomes))
    (outcomesStr (afterFailure.outcomes ++ afterDroppedResult.outcomes))

  -- EN6: correlation survives chunked intake.
  let fresh6 := EngineState.new
  let bash6 := bashParams "echo one"
  let r ← submitOkOr failures "EN6 submit bash 1" fresh6 (.bash bash6)
  failures := r.1
  let frame6 := r.2.1
  let st6 := r.2.2
  failures ← check failures "EN6 submit bash renders id 1"
    (frame6 == Frame.bash (some "1") bash6) s!"got {encodeFrame frame6}"
  let r ← stepOkOr failures "EN6 first chunk step ok" st6 chunkResp0
  failures := r.1
  let afterChunk0 := r.2
  failures ← check failures "EN6 first chunk yields no outcomes and pending assembler"
    (afterChunk0.outcomes == ([] : List EngineOutcome) &&
      afterChunk0.state.assembler != st6.assembler)
    s!"outcomes={outcomesStr afterChunk0.outcomes} state={stateStr afterChunk0.state}"
  let r ← stepOkOr failures "EN6 second chunk step ok" afterChunk0.state chunkResp1
  failures := r.1
  let afterChunk1 := r.2
  failures ← check failures "EN6 second chunk yields no outcomes and pending assembler"
    (afterChunk1.outcomes == ([] : List EngineOutcome) &&
      afterChunk1.state.assembler != st6.assembler)
    s!"outcomes={outcomesStr afterChunk1.outcomes} state={stateStr afterChunk1.state}"
  let r ← stepOkOr failures "EN6 final chunk step ok" afterChunk1.state chunkResp2
  failures := r.1
  let afterChunk2 := r.2
  failures ← expectOutcomes failures "EN6 final chunk correlates reassembled response"
    afterChunk2 [.correlatedResponse "1" "bash" bashResp1]

  -- EN7: intake refusals stay typed, with a fresh-state control chunk.
  let freshCtl := EngineState.new
  let r ← stepOkOr failures "EN7 fresh-state control chunk ok" freshCtl chunkBadJson0
  failures := r.1
  let controlChunkStep := r.2
  failures ← check failures "EN7 fresh-state control chunk accepted pending"
    (controlChunkStep.outcomes == ([] : List EngineOutcome) &&
      controlChunkStep.state.assembler != freshCtl.assembler)
    s!"outcomes={outcomesStr controlChunkStep.outcomes} state={stateStr controlChunkStep.state}"
  failures ← expectMalformedJson failures
    "EN7 reassembled invalid JSON refused as wire malformedJson"
    (Engine.step controlChunkStep.state chunkBadJson1)
  failures ← expectSequenceInterrupted failures
    "EN7 non-chunk frame while pending refused as sequenceInterrupted"
    (Engine.step controlChunkStep.state respNoId)
  failures ← expectInvalidMetadata failures
    "EN7 malformed chunk envelope refused as invalidMetadata"
    (Engine.step EngineState.new chunkMalformed)

  -- EN8: yielding agent_end yields control; non-yielding and lifecycle events emit none.
  let fresh8 := EngineState.new
  let r ← stepOkOr failures "EN8 yielding agent_end step ok" fresh8 agentEndYielded
  failures := r.1
  let afterYielded := r.2
  failures ← expectOutcomes failures "EN8 yielding agent_end emits only yielded"
    afterYielded [.yielded]
  failures ← check failures "EN8 yielding agent_end leaves state unchanged and unsettled"
    (afterYielded.state == fresh8 && afterYielded.state.settled == false)
    (stateStr afterYielded.state)
  let r ← stepOkOr failures "EN8 agent_end without yielded step ok" fresh8
    agentEndNotYieldedNone
  failures := r.1
  let afterNotYieldedNone := r.2
  failures ← expectOutcomes failures "EN8 agent_end with yielded absent emits nothing"
    afterNotYieldedNone []
  failures ← check failures "EN8 agent_end with yielded absent leaves state unchanged"
    (afterNotYieldedNone.state == fresh8) (stateStr afterNotYieldedNone.state)
  let r ← stepOkOr failures "EN8 agent_end with yielded false step ok" fresh8
    agentEndNotYieldedFalse
  failures := r.1
  let afterNotYieldedFalse := r.2
  failures ← expectOutcomes failures "EN8 agent_end with yielded false emits nothing"
    afterNotYieldedFalse []
  failures ← check failures "EN8 agent_end with yielded false leaves state unchanged"
    (afterNotYieldedFalse.state == fresh8) (stateStr afterNotYieldedFalse.state)
  let r ← stepOkOr failures "EN8 agent_start step ok" fresh8 agentStart
  failures := r.1
  let afterAgentStart := r.2
  failures ← expectOutcomes failures "EN8 agent_start emits nothing" afterAgentStart []
  failures ← check failures "EN8 agent_start leaves state unchanged"
    (afterAgentStart.state == fresh8) (stateStr afterAgentStart.state)
  let r ← stepOkOr failures "EN8 turn_start step ok" fresh8 turnStart
  failures := r.1
  let afterTurnStart := r.2
  failures ← expectOutcomes failures "EN8 turn_start emits nothing" afterTurnStart []
  failures ← check failures "EN8 turn_start leaves state unchanged"
    (afterTurnStart.state == fresh8) (stateStr afterTurnStart.state)
  let r ← stepOkOr failures "EN8 turn_end step ok" fresh8 turnEnd
  failures := r.1
  let afterTurnEnd := r.2
  failures ← expectOutcomes failures "EN8 turn_end emits nothing" afterTurnEnd []
  failures ← check failures "EN8 turn_end leaves state unchanged"
    (afterTurnEnd.state == fresh8) (stateStr afterTurnEnd.state)

  -- EN9: session_settled settles once, sticky and silent on repeat.
  let fresh9 := EngineState.new
  let r ← stepOkOr failures "EN9 session_settled step ok" fresh9 sessionSettled
  failures := r.1
  let afterSettled := r.2
  failures ← expectOutcomes failures "EN9 session_settled emits settled"
    afterSettled [.settled]
  failures ← check failures "EN9 session_settled sets settled flag true"
    afterSettled.state.settled (stateStr afterSettled.state)
  let r ← stepOkOr failures "EN9 second session_settled step ok" afterSettled.state
    sessionSettled
  failures := r.1
  let afterSecondSettled := r.2
  failures ← expectOutcomes failures "EN9 second session_settled emits nothing"
    afterSecondSettled []
  failures ← check failures "EN9 second session_settled leaves state unchanged"
    (afterSecondSettled.state == afterSettled.state) (stateStr afterSecondSettled.state)

  -- EN10: sessionSettled appends settled after the frame's own outcome.
  let fresh10a := EngineState.new
  let r ← submitOkOr failures "EN10 accepted submit prompt 1" fresh10a
    (.prompt (promptParams "hello"))
  failures := r.1
  let r ← stepOkOr failures "EN10 accepted settled prompt_result step ok" r.2.2
    promptResultCompletedSettled
  failures := r.1
  let afterAcceptedSettled := r.2
  failures ← expectOutcomes failures
    "EN10 accepted settled prompt_result appends settled after completion"
    afterAcceptedSettled
    [.promptCompleted "1" (.result true .completed none), .settled]
  failures ← check failures "EN10 accepted settled prompt_result sets settled flag true"
    afterAcceptedSettled.state.settled (stateStr afterAcceptedSettled.state)
  let fresh10b := EngineState.new
  let r ← stepOkOr failures "EN10 unknown-id settled prompt_result step ok" fresh10b
    promptResultUncorrelatedSettled
  failures := r.1
  let afterUnknownSettled := r.2
  failures ← expectOutcomes failures
    "EN10 unknown-id settled prompt_result appends settled after uncorrelatedFrame"
    afterUnknownSettled [.uncorrelatedFrame promptResultUncorrelatedSettled, .settled]
  failures ← check failures "EN10 unknown-id settled prompt_result sets settled flag true"
    afterUnknownSettled.state.settled (stateStr afterUnknownSettled.state)
  let fresh10c := EngineState.new
  let r ← submitOkOr failures "EN10 stale submit prompt 1" fresh10c
    (.prompt (promptParams "hello"))
  failures := r.1
  let st10c := r.2.2
  let r ← stepOkOr failures "EN10 stale setup prompt_result step ok" st10c
    promptResultCompleted
  failures := r.1
  let afterStaleSetup := r.2
  failures ← expectOutcomes failures "EN10 stale setup completes prompt once"
    afterStaleSetup [.promptCompleted "1" (.result true .completed none)]
  let r ← stepOkOr failures "EN10 stale settled prompt_result step ok"
    afterStaleSetup.state promptResultAbortedSettled
  failures := r.1
  let afterStaleSettled := r.2
  failures ← expectOutcomes failures
    "EN10 stale settled prompt_result appends settled after stalePromptCompletion"
    afterStaleSettled
    [.stalePromptCompletion "1" (.result true .aborted none), .settled]
  failures ← check failures "EN10 stale settled prompt_result sets settled flag true"
    afterStaleSettled.state.settled (stateStr afterStaleSettled.state)

  -- EN11: a scripted mixed event sequence reduces to exactly the yield/settle transitions.
  let mut state11 := EngineState.new
  let mut outcomes11 : List EngineOutcome := []
  let r ← stepOkOr failures "EN11 step agent_start ok" state11 agentStart
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step yielding agent_end ok" state11 agentEndYielded
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step turn_start ok" state11 turnStart
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step turn_end ok" state11 turnEnd
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step non-yielding agent_end ok" state11
    agentEndNotYieldedNone
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step session_settled ok" state11 sessionSettled
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step second yielding agent_end ok" state11
    agentEndYielded
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  let r ← stepOkOr failures "EN11 step second session_settled ok" state11 sessionSettled
  failures := r.1
  state11 := r.2.state
  outcomes11 := outcomes11 ++ r.2.outcomes
  failures ← check failures
    "EN11 mixed sequence reduces to yielded, settled, yielded"
    (outcomes11 == [.yielded, .settled, .yielded]) (outcomesStr outcomes11)
  failures ← check failures "EN11 final state settled true"
    state11.settled (stateStr state11)

  let e3Failures ← runE3
  failures := failures + e3Failures
  let e4Failures ← runE4
  failures := failures + e4Failures
  let e6Failures ← runE6
  failures := failures + e6Failures
  let e7Failures ← runE7
  failures := failures + e7Failures

  if failures == 0 then
    IO.println "engine checks: all passed"
    pure 0
  else
    IO.println s!"engine checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
