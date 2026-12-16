import OmpRpc.Engine
import OmpRpc.Message
import OmpRpc.Value
import OmpRpc.Wire

/-! Executed checks for the conversation message surface: content-block decoding and
round-trips, delta reassembly across fragmented `message_update` frames, typed
`get_messages` payloads, strict discriminator refusals, and engine reduction of the
fragmented stream. Every check drives the public `decodeFrame`, `encodeFrame`,
`AssistantMessageAccumulator`, and `Engine.step` entry points and exits nonzero on any
mismatch. -/

private instance : Repr Frame where
  reprPrec frame _ := Std.Format.text (encodeFrame frame)

private instance : Repr Lean.Json where
  reprPrec json _ := Std.Format.text (Lean.Json.compress json)

private instance : Repr AssistantMessage where
  reprPrec message _ :=
    Std.Format.text (encodeFrame (.message_end (.assistant message) none))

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

private def readLines (name : String) : IO (List String) := do
  let s ← IO.FS.readFile (System.FilePath.mk s!"fixtures/{name}")
  pure (s.splitOn "\n" |>.filter (fun line => !line.isEmpty))

private def expectedUserMessage : UserMessage :=
  {
    content := .blocks [
      .text { text := "caption", textSignature := none },
      .image
        {
          data := "iVBORw0KGgo=",
          mimeType := "image/png",
          detail := some .auto,
          url := none,
          providerFile := none
        },
      .audio
        {
          data := "UklGRg==",
          mimeType := "audio/wav",
          format := some "wav",
          sampleRate := none,
          durationSeconds := none,
          sourcePath := none
        }
    ],
    parentIrc := none,
    synthetic := none,
    steering := none,
    liveSteered := none,
    historyRewriteAt := none,
    attribution := none,
    providerPayload := none,
    timestamp := 1.0
  }

private def expectedAssistantMessage : AssistantMessage :=
  {
    content := [
      .text { text := "hi", textSignature := none },
      .thinking
        { thinking := "why", thinkingSignature := none, itemId := none, narration := none },
      .redactedThinking { data := "AAAA" },
      .fallback
        {
          «from» := Lean.Json.mkObj [("provider", Lean.Json.str "a")],
          to := Lean.Json.mkObj [("provider", Lean.Json.str "b")]
        },
      .anthropicServerTool
        { block := Lean.Json.mkObj [("name", Lean.Json.str "web_search")] },
      .image
        {
          data := "iVBORw0KGgo=",
          mimeType := "image/png",
          detail := none,
          url := none,
          providerFile := none
        },
      .toolCall
        {
          id := "call-1",
          name := "bash",
          arguments := Lean.Json.mkObj [("command", Lean.Json.str "ls")],
          thoughtSignature := none,
          intent := none,
          rawBlock := none,
          customWireName := none,
          providerMetadata := none
        }
    ],
    api := "anthropic-messages",
    provider := "p1",
    model := "m1",
    responseId := none,
    upstreamProvider := none,
    upstreamModel := none,
    usage :=
      {
        input := 1,
        output := 2,
        cacheRead := 0,
        cacheWrite := 0,
        totalTokens := 3,
        contextTokens := none,
        premiumRequests := none,
        reasoningTokens := none,
        orchestration := none,
        cttl := none,
        server := none,
        credits := none,
        aiu := none,
        aiuMissing := none,
        tokensMissing := none,
        cost := { input := 0.0, output := 0.0, cacheRead := 0.0, cacheWrite := 0.0, total := 0.0 }
      },
    stopReason := .toolUse,
    errorMessage := none,
    errorStatus := none,
    errorId := none,
    providerPayload := none,
    timestamp := 2.0,
    duration := none,
    ttft := none,
    completedAt := none
  }

private def expectedToolResultMessage : ToolResultMessage :=
  {
    toolCallId := "call-1",
    toolName := "bash",
    content := [.text { text := "ok", textSignature := none }],
    details := none,
    isError := false,
    attribution := none,
    prunedAt := none,
    useless := none,
    noop := none,
    timestamp := 3.0
  }

private def expectedContentBlocksFrame : Frame :=
  .agent_end
    [.user expectedUserMessage, .assistant expectedAssistantMessage,
      .toolResult expectedToolResultMessage]
    none none none none none none

private def expectedGetMessagesDeveloper : DeveloperMessage :=
  {
    content := .text "plain text",
    attribution := none,
    synthetic := none,
    userInitiated := none,
    providerPayload := none,
    timestamp := 4.0
  }

private def expectedGetMessagesFrame : Frame :=
  .response (some "m1") "get_messages" true
    (.getMessages
      [.user expectedUserMessage, .assistant expectedAssistantMessage,
        .toolResult expectedToolResultMessage, .developer expectedGetMessagesDeveloper])
    none none

private def expectedRolesUserMessage : UserMessage :=
  {
    content := .text "plain text",
    parentIrc := none,
    synthetic := none,
    steering := none,
    liveSteered := none,
    historyRewriteAt := none,
    attribution := none,
    providerPayload := none,
    timestamp := 1.0
  }

private def expectedRolesDeveloperMessage : DeveloperMessage :=
  {
    content := .text "plain text",
    attribution := none,
    synthetic := none,
    userInitiated := none,
    providerPayload := none,
    timestamp := 2.0
  }

private def expectedRolesAssistantMessage : AssistantMessage :=
  {
    content := [],
    api := "anthropic-messages",
    provider := "p1",
    model := "m1",
    responseId := none,
    upstreamProvider := none,
    upstreamModel := none,
    usage :=
      {
        input := 0,
        output := 0,
        cacheRead := 0,
        cacheWrite := 0,
        totalTokens := 0,
        contextTokens := none,
        premiumRequests := none,
        reasoningTokens := none,
        orchestration := none,
        cttl := none,
        server := none,
        credits := none,
        aiu := none,
        aiuMissing := none,
        tokensMissing := none,
        cost := { input := 0.0, output := 0.0, cacheRead := 0.0, cacheWrite := 0.0, total := 0.0 }
      },
    stopReason := .stop,
    errorMessage := none,
    errorStatus := none,
    errorId := none,
    providerPayload := none,
    timestamp := 3.0,
    duration := none,
    ttft := none,
    completedAt := none
  }

private def expectedRolesToolResultMessage : ToolResultMessage :=
  {
    toolCallId := "call-1",
    toolName := "bash",
    content := [.text { text := "ok", textSignature := none }],
    details := none,
    isError := false,
    attribution := none,
    prunedAt := none,
    useless := none,
    noop := none,
    timestamp := 4.0
  }

private def expectedRolesBashExecutionMessage : BashExecutionMessage :=
  {
    command := "echo hi",
    output := "hi",
    exitCode := none,
    cancelled := false,
    truncated := false,
    images := none,
    «meta» := none,
    timestamp := 5.0,
    excludeFromContext := none
  }

private def expectedRolesPythonExecutionMessage : PythonExecutionMessage :=
  {
    code := "print(1)",
    output := "1",
    exitCode := none,
    cancelled := false,
    truncated := false,
    «meta» := none,
    timestamp := 6.0,
    excludeFromContext := none
  }

private def expectedRolesCustomMessage : CustomMessage :=
  {
    customType := "note",
    content := .text "plain text",
    display := true,
    details := none,
    attribution := none,
    timestamp := 7.0,
    excludeFromContext := none
  }

private def expectedRolesHookMessage : HookMessage :=
  {
    customType := "guard",
    content := .text "plain text",
    display := true,
    details := none,
    attribution := none,
    timestamp := 8.0
  }

private def expectedRolesBranchSummaryMessage : BranchSummaryMessage :=
  {
    summary := "branched",
    fromId := "b1",
    timestamp := 9.0
  }

private def expectedRolesCompactionSummaryMessage : CompactionSummaryMessage :=
  {
    summary := "compacted",
    shortSummary := none,
    tokensBefore := 100,
    tokensAfter := none,
    method := none,
    providerPayload := none,
    timestamp := 10.0
  }

private def expectedRolesFileMentionMessage : FileMentionMessage :=
  {
    files := [
      {
        path := "src/main.lean",
        content := "def main := 1",
        lineCount := none,
        byteSize := none,
        skippedReason := none,
        image := none
      }
    ],
    timestamp := 11.0
  }

private def expectedMessageRolesFrame : Frame :=
  .agent_end
    [.user expectedRolesUserMessage, .developer expectedRolesDeveloperMessage,
      .assistant expectedRolesAssistantMessage, .toolResult expectedRolesToolResultMessage,
      .bashExecution expectedRolesBashExecutionMessage,
      .pythonExecution expectedRolesPythonExecutionMessage,
      .custom expectedRolesCustomMessage, .hookMessage expectedRolesHookMessage,
      .branchSummary expectedRolesBranchSummaryMessage,
      .compactionSummary expectedRolesCompactionSummaryMessage,
      .fileMention expectedRolesFileMentionMessage]
    none none none none none none

private def expectedStreamFinal : AssistantMessage :=
  {
    content := [
      .text { text := "hello world", textSignature := some "sig-text" },
      .thinking
        {
          thinking := "reason",
          thinkingSignature := some "sig-thinking",
          itemId := some "item-1",
          narration := some true
        },
      .toolCall
        {
          id := "call1",
          name := "bash",
          arguments := Lean.Json.mkObj [("command", Lean.Json.str "ls")],
          thoughtSignature := none,
          intent := none,
          rawBlock := none,
          customWireName := none,
          providerMetadata := none
        }
    ],
    api := "anthropic-messages",
    provider := "p1",
    model := "m1",
    responseId := none,
    upstreamProvider := none,
    upstreamModel := none,
    usage :=
      {
        input := 10,
        output := 20,
        cacheRead := 0,
        cacheWrite := 0,
        totalTokens := 30,
        contextTokens := none,
        premiumRequests := none,
        reasoningTokens := none,
        orchestration := none,
        cttl := none,
        server := none,
        credits := none,
        aiu := none,
        aiuMissing := none,
        tokensMissing := none,
        cost :=
          { input := 0.25, output := 0.5, cacheRead := 0.0, cacheWrite := 0.0, total := 0.75 }
      },
    stopReason := .toolUse,
    errorMessage := none,
    errorStatus := none,
    errorId := none,
    providerPayload := none,
    timestamp := 10.0,
    duration := none,
    ttft := none,
    completedAt := none
  }

private def roundTripFrame (failures : Nat) (name : String) (text : String)
    (expected : Frame) : IO Nat := do
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 text) with
  | .ok decoded =>
      let failures ← check failures s!"{name} decodes to typed value" (decoded == expected)
        s!"decoded {reprStr decoded} != {reprStr expected}"
      let encoded := encodeFrame decoded
      match decodeFrame defaultMaxFrameBytes (String.toUTF8 encoded) with
      | .ok again =>
          check failures s!"{name} encode-decode round-trip" (again == expected)
            s!"re-decoded {reprStr again} != {reprStr expected}"
      | .error err =>
          check failures s!"{name} encode-decode round-trip" false s!"refused: {reprStr err}"
  | .error err =>
      check failures s!"{name} decodes to typed value" false s!"refused: {reprStr err}"

private def expectBadShape (failures : Nat) (name : String) (text : String)
    (needle : String) : IO Nat := do
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 text) with
  | .error (.badFrameShape detail) =>
      let names := (detail.splitOn needle).length > 1
      check failures name (detail != "" && names)
        s!"detail {detail} does not name {needle}"
  | .error other =>
      check failures name false s!"wrong error {reprStr other}"
  | .ok frame =>
      check failures name false s!"decoded {reprStr frame}"

private def runStream (failures : Nat) : IO Nat := do
  let lines ← readLines "stream.jsonl"
  let mut failures := failures
  let mut acc := AssistantMessageAccumulator.new
  let mut delivered : Option (Option AssistantMessage × AssistantMessage) := none
  let mut starts := 0
  let mut ends := 0
  let mut textDeltas := 0
  let mut messageIdSeen : Option String := none
  let mut roundTripOk := true
  let mut roundTripDetail := ""
  for line in lines do
    match decodeFrame defaultMaxFrameBytes (String.toUTF8 line) with
    | .error err =>
        failures ← check failures "stream frame decodes" false s!"refused: {reprStr err}"
    | .ok frame =>
        let encoded := encodeFrame frame
        match decodeFrame defaultMaxFrameBytes (String.toUTF8 encoded) with
        | .ok again =>
            if again != frame then
              roundTripOk := false
              roundTripDetail := s!"re-decoded differs: {reprStr again} != {reprStr frame}"
        | .error err =>
            roundTripOk := false
            roundTripDetail := s!"re-encode refused: {reprStr err}"
        match frame with
        | .message_start _ messageId =>
            starts := starts + 1
            messageIdSeen := messageId
        | .message_update _ event messageId =>
            acc := acc.apply messageId event
            match event with
            | .textDelta _ _ _ => textDeltas := textDeltas + 1
            | _ => pure ()
        | .message_end message messageId =>
            ends := ends + 1
            match message with
            | .assistant m => delivered := some (acc.assemble? messageId, m)
            | _ => pure ()
        | _ => pure ()
  failures ← check failures "stream frame count" (lines.length == 13)
    s!"got {lines.length}"
  failures ← check failures "stream has one message_start" (starts == 1) s!"got {starts}"
  failures ← check failures "stream has one message_end" (ends == 1) s!"got {ends}"
  failures ← check failures "stream messageId is shared" (messageIdSeen == some "msg-1")
    s!"got {reprStr messageIdSeen}"
  failures ← check failures "stream fragments text across frames" (textDeltas == 2)
    s!"got {textDeltas}"
  failures ← check failures "stream frames encode-decode round-trip" roundTripOk roundTripDetail
  match delivered with
  | some (some assembled, expected) =>
      failures ← check failures "accumulator matches delivered message_end message"
        (assembled == expected) s!"assembled {reprStr assembled} != delivered {reprStr expected}"
      failures ← check failures "accumulator matches expected stream message"
        (assembled == expectedStreamFinal)
        s!"assembled {reprStr assembled} != expected {reprStr expectedStreamFinal}"
  | _ =>
      failures ← check failures "stream delivers an assistant message" false
        "no assembled message or no assistant message_end"
  pure failures

private def validAssistantJson : String :=
  "{\"role\":\"assistant\",\"content\":[],\"api\":\"anthropic-messages\",\"provider\":\"p1\"," ++
  "\"model\":\"m1\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0," ++
  "\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0," ++
  "\"total\":0}},\"stopReason\":\"stop\",\"timestamp\":0}"

private def streamDeltaOutcomes (frames : List Frame) : List EngineOutcome :=
  frames.filterMap fun frame =>
    match frame with
    | .message_update _ event messageId => some (.messageDelta messageId event)
    | _ => none

private def runEngineReduction (failures : Nat) : IO Nat := do
  let lines ← readLines "stream.jsonl"
  let mut failures := failures
  let mut state := EngineState.new
  let mut emitted : List EngineOutcome := []
  let mut decodedFrames : List Frame := []
  let mut delivered : Option (Option String × AgentMessage) := none
  let mut assemblyAfterEnd : Option AssistantMessage := none
  let mut repliesAllEmpty := true
  let mut consumed := 0
  for line in lines do
    match decodeFrame defaultMaxFrameBytes (String.toUTF8 line) with
    | .error err =>
        failures ← check failures "engine stream frame decodes" false
          s!"refused: {reprStr err}"
    | .ok frame =>
        decodedFrames := decodedFrames ++ [frame]
        match Engine.step state frame with
        | .error err =>
            failures ← check failures "engine stream step succeeds" false
              s!"engine refused: {reprStr err}"
        | .ok step =>
            consumed := consumed + 1
            state := step.state
            emitted := emitted ++ step.outcomes
            if step.replies != [] then
              repliesAllEmpty := false
            match frame with
            | .message_end message messageId =>
                delivered := some (messageId, message)
                assemblyAfterEnd := state.messageAssembly.assemble? messageId
            | _ => pure ()
  failures ← check failures "engine consumed all stream frames" (consumed == lines.length)
    s!"consumed {consumed} of {lines.length}"
  failures ← check failures "engine message frames emit no replies" repliesAllEmpty
    "a message frame produced a reply"
  failures ← check failures "engine clears in-flight assembly at message_end"
    (assemblyAfterEnd == none) "assembly still present after message_end"
  failures ← check failures "engine message stream leaves fresh state"
    (state == EngineState.new) "engine state differs from EngineState.new"
  let expectedDeltas := streamDeltaOutcomes decodedFrames
  let deliveredOutcomes :=
    emitted.filter (fun outcome =>
      match outcome with
      | .messageDelivered .. => true
      | _ => false)
  match delivered, deliveredOutcomes with
  | some (messageId, message), [.messageDelivered outId outMessage] =>
      failures ← check failures "engine emits one messageDelivered outcome"
        (outId == messageId && outMessage == message)
        "outcome differs from message_end frame's messageId or message"
      failures ← check failures "engine delivered message is typed assistant"
        (message == .assistant expectedStreamFinal)
        "delivered message differs from expected"
      let mut acc := AssistantMessageAccumulator.new
      for line in lines do
        match decodeFrame defaultMaxFrameBytes (String.toUTF8 line) with
        | .ok (.message_update _ event updateId) =>
            acc := acc.apply updateId event
        | _ => pure ()
      let assembly := acc.assemble? messageId
      failures ← check failures "engine delivered message matches accumulator assembly"
        (match assembly, message with
         | some assembled, .assistant m => assembled == m
         | _, _ => false)
        "delivered message differs from pure accumulator assembly"
      failures ← check failures
        "engine conforming stream emits each typed delta then messageDelivered"
        (emitted == expectedDeltas ++ [.messageDelivered outId outMessage])
        s!"got {emitted.length} outcome(s), expected {expectedDeltas.length + 1}"
  | _, _ =>
      failures ← check failures "engine emits one messageDelivered outcome" false
        s!"outcomes count {emitted.length}"
  let orphanEnd : Frame := .message_end (.assistant expectedStreamFinal) (some "orphan")
  match Engine.step EngineState.new orphanEnd with
  | .ok step =>
      failures ← check failures "orphan message_end emits no outcome"
        (step.outcomes == [] && step.replies == [] && step.state == EngineState.new)
        "orphan message_end changed state or emitted"
  | .error err =>
      failures ← check failures "orphan message_end emits no outcome" false
        s!"refused: {reprStr err}"
  let orphanEvent : AssistantMessageEvent := .textDelta 0 "x" expectedStreamFinal
  let orphanUpdate : Frame :=
    .message_update (.assistant expectedStreamFinal) orphanEvent none
  match Engine.step EngineState.new orphanUpdate with
  | .ok step =>
      let applied := step.state.messageAssembly.assemble? none != none
      failures ← check failures "orphan message_update applies and emits its raw delta"
        (step.outcomes == [.messageDelta none orphanEvent] && step.replies == [] && applied)
        "orphan message_update did not apply or emitted other than its delta"
  | .error err =>
      failures ← check failures "orphan message_update applies and emits its raw delta" false
        s!"refused: {reprStr err}"
  pure failures

private def runDivergentReassembly (failures : Nat) : IO Nat := do
  let lines ← readLines "stream_divergent.jsonl"
  let mut failures := failures
  let mut state := EngineState.new
  let mut emitted : List EngineOutcome := []
  let mut consumed := 0
  let mut repliesAllEmpty := true
  let mut assembly := AssistantMessageAccumulator.new
  let mut deltaOutcomes : List EngineOutcome := []
  let mut endFrame : Option (Option String × AgentMessage) := none
  for line in lines do
    match decodeFrame defaultMaxFrameBytes (String.toUTF8 line) with
    | .error err =>
        failures ← check failures "divergent stream frame decodes" false
          s!"refused: {reprStr err}"
    | .ok frame =>
        match frame with
        | .message_update _ event messageId =>
            assembly := assembly.apply messageId event
            deltaOutcomes := deltaOutcomes ++ [.messageDelta messageId event]
        | .message_end message messageId =>
            endFrame := some (messageId, message)
        | _ => pure ()
        match Engine.step state frame with
        | .error err =>
            failures ← check failures "divergent stream step succeeds" false
              s!"engine refused: {reprStr err}"
        | .ok step =>
            consumed := consumed + 1
            state := step.state
            emitted := emitted ++ step.outcomes
            if step.replies != [] then
              repliesAllEmpty := false
  failures ← check failures "divergent stream consumed all frames"
    (consumed == lines.length) s!"consumed {consumed} of {lines.length}"
  failures ← check failures "divergent stream emits no replies" repliesAllEmpty
    "a message frame produced a reply"
  failures ← check failures "divergent stream leaves fresh state"
    (state == EngineState.new) "engine state differs from EngineState.new"
  match endFrame with
  | none =>
      failures ← check failures "divergent stream delivers a message_end frame" false
        "no message_end frame decoded"
  | some (frameMessageId, frameMessage) =>
      match assembly.assemble? frameMessageId with
      | none =>
          failures ← check failures "divergent stream assembles message_update events" false
            s!"no assembly for {reprStr frameMessageId}"
      | some assembled =>
          failures ← check failures
            "divergent stream assembly is the expected hello world message"
            (assembled == expectedStreamFinal)
            s!"assembled {reprStr assembled} != expected {reprStr expectedStreamFinal}"
          let expectedOutcomes : List EngineOutcome :=
            deltaOutcomes ++
              [.messageDelivered frameMessageId frameMessage,
                .messageMismatch frameMessageId assembled]
          failures ← check failures
            "engine emits each typed delta then messageDelivered then messageMismatch with frame and assembly operands"
            (emitted == expectedOutcomes)
            s!"got {emitted.length} outcome(s), expected {expectedOutcomes.length}"
  pure failures

private def run : IO UInt32 := do
  let mut failures := 0

  -- Scenario 1: content blocks and all message roles decode, encode, and round-trip.
  let contentText ← readText "content_blocks.jsonl"
  failures ← roundTripFrame failures "content_blocks" contentText expectedContentBlocksFrame
  let rolesText ← readText "message_roles.jsonl"
  failures ← roundTripFrame failures "message_roles" rolesText expectedMessageRolesFrame

  -- Scenario 2: fragmented message_update stream reassembles to the delivered message.
  failures ← runStream failures

  -- Scenario 3: get_messages response payload decodes to typed AgentMessage values.
  let messagesText ← readText "get_messages_response.jsonl"
  failures ← roundTripFrame failures "get_messages_response" messagesText expectedGetMessagesFrame

  -- Scenario 5: engine reduction across the scripted fragmented stream.
  failures ← runEngineReduction failures

  -- Scenario 6: reassembly divergence is observed, not silent.
  failures ← runDivergentReassembly failures

  -- Scenario 4: strict discriminator refusals with affirmative controls.
  let unknownRole :=
    "{\"type\":\"message_end\",\"message\":{\"role\":\"futureRole\",\"timestamp\":0}}"
  failures ← expectBadShape failures "unknown message role refused as badFrameShape"
    unknownRole "role"
  let unknownBlock :=
    "{\"type\":\"message_end\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"futureBlock\"}]," ++
    "\"timestamp\":0}}"
  failures ← expectBadShape failures "unknown content block type refused as badFrameShape"
    unknownBlock "content block type"
  let unknownEvent :=
    "{\"type\":\"message_update\",\"message\":" ++ validAssistantJson ++
    ",\"assistantMessageEvent\":{\"type\":\"future_delta\",\"partial\":" ++ validAssistantJson ++
    "}}"
  failures ← expectBadShape failures "unknown assistant event type refused as badFrameShape"
    unknownEvent "AssistantMessageEvent"

  if failures == 0 then
    IO.println "message checks: all passed"
    pure 0
  else
    IO.println s!"message checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
