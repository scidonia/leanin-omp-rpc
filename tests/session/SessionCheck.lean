import OmpRpc.Session
import OmpRpc.Value
import OmpRpc.Wire

/-! Executed checks for the pure `OmpRpc.Session` submission and correlation core.
Every scenario drives the public `Session.submit` and `Session.step` entry points over
deterministic scripted frames and exits nonzero on any mismatch. Fixtures are
hand-written sanitized JSONL read by this harness only. -/

private def stripNewline (s : String) : String :=
  match s.toList.reverse with
  | '\n' :: rest => String.ofList rest.reverse
  | _ => s

private def readText (name : String) : IO String := do
  let s ← IO.FS.readFile (System.FilePath.mk s!"fixtures/{name}")
  pure (stripNewline s)

private def readBytes (name : String) : IO ByteArray := do
  let text ← readText name
  pure (String.toUTF8 text)

/-- Deliver one scripted transcript line as a newline-terminated raw chunk; the driver's
framing state strips the delimiter back off. -/
private def lineRead (bytes : ByteArray) : SessionRead :=
  .chunk (bytes ++ ByteArray.mk #[0x0A])

private def loadFrame (name : String) : IO Frame := do
  let text ← readText name
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 text) with
  | .ok frame => pure frame
  | .error err => throw (IO.userError s!"fixture {name} decode failed: {reprStr err}")

private structure Assertion where
  label : String
  ok : Bool
  detail : String

private def checkEq [BEq α] (label : String) (actual expected : α)
    (render : α → String) : Assertion :=
  { label := label
    ok := actual == expected
    detail := s!"actual={render actual} expected={render expected}" }

private def checkBool (label : String) (ok : Bool) (detail : String) : Assertion :=
  { label := label, ok := ok, detail := detail }

private def report (id : String) (setupError : Option String)
    (assertions : List Assertion) : IO Nat := do
  match setupError with
  | some message =>
      IO.println s!"FAIL {id}: setup failure: {message}"
      pure 1
  | none =>
      let failed := assertions.filter (fun a => !a.ok)
      if failed.isEmpty then
        IO.println s!"PASS {id}"
        pure 0
      else
        for a in failed do
          IO.println s!"FAIL {id} {a.label}: {a.detail}"
        pure failed.length

private def submitOk (state : SessionDriverState) (request : SessionRequest) :
    Except String (Frame × SessionDriverState) :=
  match Session.submit state request with
  | .ok result => .ok result
  | .error err => .error s!"submit refused: {reprStr err}"

private def stepOk (state : SessionDriverState) (frame : Frame) :
    Except String SessionStep :=
  match Session.step state frame with
  | .ok result => .ok result
  | .error err => .error s!"step refused: {reprStr err}"

private def statusStr : SubmissionState → String
  | .awaiting => "awaiting"
  | .finished => "finished"

private def submissionsStr (entries : List (String × SubmissionRecord)) : String :=
  entries.foldl (fun acc (id, record) =>
    acc ++ s!"({id},{record.command},{statusStr record.status}) ") "(empty)"

private def promptTableStr (entries : List (String × PromptProgress)) : String :=
  entries.foldl (fun acc (id, progress) =>
    let label := match progress with
      | .awaitingResult => "awaitingResult"
      | .completed => "completed"
    acc ++ s!"({id},{label}) ") "(empty)"

private def completionStr : PromptCompletion → String
  | .localAck ack => s!"localAck(agentInvoked={reprStr ack.agentInvoked})"
  | .result agentInvoked status _error =>
      let statusLabel := match status with
        | .completed => "completed"
        | .aborted => "aborted"
        | .error => "error"
      s!"result({agentInvoked},{statusLabel})"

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

private def eventStr : SessionEvent → String
  | .completed id command response =>
      s!"completed({id},{command},{encodeFrame response})"
  | .failed command id error code =>
      s!"failed({command},{id},{reprStr error},{reprStr code})"
  | .completionRefused id command detail =>
      s!"completionRefused({id},{command},{reprStr detail})"
  | .staleCompletion id command frame =>
      s!"staleCompletion({id},{command},{encodeFrame frame})"
  | .uncorrelatedFrame frame => s!"uncorrelatedFrame({encodeFrame frame})"
  | .promptCompleted id completion => s!"promptCompleted({id},{completionStr completion})"
  | .promptNotAccepted id error code =>
      s!"promptNotAccepted({id},{reprStr error},{reprStr code})"
  | .yielded => "yielded"
  | .settled => "settled"
  | .messageDelivered messageId _ => s!"messageDelivered({reprStr messageId})"
  | .messageMismatch messageId _ => s!"messageMismatch({reprStr messageId})"
  | .messageDelta messageId event =>
      s!"messageDelta({reprStr messageId},{assistantEventStr event})"
  | .tier3Event _ _ => "tier3Event"

private def eventsStr (events : List SessionEvent) : String :=
  events.foldl (fun acc event => acc ++ eventStr event ++ "; ") "(empty)"

private def completedCount (id : String) (events : List SessionEvent) : Nat :=
  (events.filter fun event =>
    match event with
    | .completed eventId _ _ => eventId == id
    | _ => false).length

private def promptCompletedCount (id : String) (events : List SessionEvent) : Nat :=
  (events.filter fun event =>
    match event with
    | .promptCompleted eventId _ => eventId == id
    | _ => false).length

private def settledCount (events : List SessionEvent) : Nat :=
  (events.filter fun event =>
    match event with
    | .settled => true
    | _ => false).length

private def runSS1 : IO Nat := do
  let commandFixture ← readText "command_set_label_1.jsonl"
  let labelParams : SetLabelParams := { entryId := "e1", label := some "bug" }
  let promptParams : PromptParams :=
    { message := "hello", images := none, streamingBehavior := none }
  let bashParams : BashParams := { command := "ls", excludeFromContext := some true }
  let expectedBashParams : BashParams := { command := "ls", excludeFromContext := none }
  let result : Except String (List Assertion) := do
    let (frame1, st1) ← submitOk SessionDriverState.new (.set_label labelParams)
    let (frame2, st2) ← submitOk st1 (.prompt promptParams)
    let (frame3, st3) ← submitOk st2 (.bash bashParams)
    let expectedLabelFrame : Frame := .set_label (some "1") labelParams
    let expectedPromptFrame : Frame := .prompt (some "2") promptParams
    let expectedBashFrame : Frame := .bash (some "3") expectedBashParams
    pure
      [ checkEq "set_label frame bytes equal fixture"
          (encodeFrame frame1) commandFixture (fun s => reprStr s),
        checkBool "set_label frame equals expected frame"
          (frame1 == expectedLabelFrame) s!"actual={encodeFrame frame1}",
        checkEq "prompt frame equals expected encodeFrame"
          (encodeFrame frame2) (encodeFrame expectedPromptFrame) (fun s => reprStr s),
        checkEq "bash withholds excludeFromContext before capability"
          (encodeFrame frame3) (encodeFrame expectedBashFrame) (fun s => reprStr s),
        checkEq "nextId advances across all submissions" st3.engine.nextId 4 toString,
        checkEq "pendingCommands holds all correlation entries"
          st3.engine.pendingCommands
          [("1", "set_label"), ("2", "prompt"), ("3", "bash")]
          (fun entries => reprStr entries),
        checkEq "pendingPrompts registers the prompt"
          st3.engine.pendingPrompts [("2", .awaitingResult)] promptTableStr,
        checkEq "submissions registered awaiting"
          st3.submissions
          [("1", { command := "set_label", status := .awaiting }),
           ("2", { command := "prompt", status := .awaiting }),
           ("3", { command := "bash", status := .awaiting })]
          submissionsStr,
        checkBool "submission queues no events" st3.events.isEmpty
          s!"events={eventsStr st3.events}" ]
  match result with
  | .ok assertions => report "SS1" none assertions
  | .error message => report "SS1" (some message) []

private def cv2Core (abort2 getState3 steer1 : Frame) : Except String (List Assertion) := do
  let steerParams : SteerParams := { message := "go", images := none }
  let (_, st1) ← submitOk SessionDriverState.new (.steer steerParams)
  let (_, st2) ← submitOk st1 .abort
  let (_, st3) ← submitOk st2 .get_state
  let step1 ← stepOk st3 abort2
  let step2 ← stepOk step1.state getState3
  let step3 ← stepOk step2.state steer1
  let expectedEvents : List SessionEvent :=
    [ .completed "2" "abort" abort2,
      .completed "3" "get_state" getState3,
      .completed "1" "steer" steer1 ]
  pure
    [ checkEq "first response correlates to abort id 2"
        step1.events [.completed "2" "abort" abort2] eventsStr,
      checkEq "pendingCommands drops only the responded id"
        step1.state.engine.pendingCommands
        [("1", "steer"), ("3", "get_state")] (fun entries => reprStr entries),
      checkEq "second response correlates to get_state id 3"
        step2.events [.completed "3" "get_state" getState3] eventsStr,
      checkEq "third response correlates to steer id 1"
        step3.events [.completed "1" "steer" steer1] eventsStr,
      checkEq "queued events keep emission order"
        step3.state.events expectedEvents eventsStr,
      checkBool "each id completed exactly once"
        (completedCount "1" step3.state.events == 1
          && completedCount "2" step3.state.events == 1
          && completedCount "3" step3.state.events == 1)
        (eventsStr step3.state.events),
      checkEq "all submissions finished" step3.state.submissions
        [("1", { command := "steer", status := .finished }),
         ("2", { command := "abort", status := .finished }),
         ("3", { command := "get_state", status := .finished })]
        submissionsStr,
      checkEq "pendingCommands empty after all responses"
        step3.state.engine.pendingCommands []
        (fun entries => reprStr entries) ]

private def runSS2 : IO Nat := do
  let abort2 ← loadFrame "response_abort_2.jsonl"
  let getState3 ← loadFrame "response_get_state_3.jsonl"
  let steer1 ← loadFrame "response_steer_1.jsonl"
  match cv2Core abort2 getState3 steer1 with
  | .ok assertions => report "SS2" none assertions
  | .error message => report "SS2" (some message) []

private def cv3Core (abort1 : Frame) : Except String (List Assertion) := do
  let (_, st1) ← submitOk SessionDriverState.new .abort
  let step1 ← stepOk st1 abort1
  let step2 ← stepOk step1.state abort1
  pure
    [ checkEq "first terminator completes"
        step1.events [.completed "1" "abort" abort1] eventsStr,
      checkEq "duplicate terminator surfaces stale"
        step2.events [.staleCompletion "1" "abort" abort1] eventsStr,
      checkBool "duplicate terminator is not a second success"
        (completedCount "1" step2.state.events == 1)
        s!"completedCount={completedCount "1" step2.state.events} events={eventsStr step2.state.events}",
      checkEq "queue keeps completion then stale"
        step2.state.events
        [.completed "1" "abort" abort1, .staleCompletion "1" "abort" abort1]
        eventsStr ]

private def runSS3 : IO Nat := do
  let abort1 ← loadFrame "response_abort_1.jsonl"
  match cv3Core abort1 with
  | .ok assertions => report "SS3" none assertions
  | .error message => report "SS3" (some message) []

private def cv4Core (failure abort2 : Frame) : Except String (List Assertion) := do
  let steerParams : SteerParams := { message := "go", images := none }
  let (_, st1) ← submitOk SessionDriverState.new (.steer steerParams)
  let failedStep ← stepOk st1 failure
  let (_, st2) ← submitOk failedStep.state .abort
  let nextStep ← stepOk st2 abort2
  pure
    [ checkEq "failure surfaces as typed failure for steer id 1"
        failedStep.events
        [.failed "steer" "1" (some "busy") (some "session_busy")]
        eventsStr,
      checkEq "next command completes after failure"
        nextStep.events [.completed "2" "abort" abort2] eventsStr,
      checkEq "submissions record failure terminal and next finished"
        nextStep.state.submissions
        [("1", { command := "steer", status := .finished }),
         ("2", { command := "abort", status := .finished })]
        submissionsStr,
      checkEq "session has no pending commands after recovery"
        nextStep.state.engine.pendingCommands []
        (fun entries => reprStr entries),
      checkEq "queued events are failure then completion"
        nextStep.state.events
        [.failed "steer" "1" (some "busy") (some "session_busy"),
         .completed "2" "abort" abort2]
        eventsStr ]

private def runSS4 : IO Nat := do
  let failure ← loadFrame "response_steer_failure_1.jsonl"
  let abort2 ← loadFrame "response_abort_2.jsonl"
  match cv4Core failure abort2 with
  | .ok assertions => report "SS4" none assertions
  | .error message => report "SS4" (some message) []

private def cv5Core (ack promptResult : Frame) : Except String (List Assertion) := do
  let promptParams : PromptParams :=
    { message := "hello", images := none, streamingBehavior := none }
  let (frame1, st1) ← submitOk SessionDriverState.new (.prompt promptParams)
  let ackStep ← stepOk st1 ack
  let resultStep ← stepOk ackStep.state promptResult
  let duplicateStep ← stepOk resultStep.state promptResult
  pure
    [ checkEq "prompt renders under id 1"
        (encodeFrame frame1) (encodeFrame (Frame.prompt (some "1") promptParams))
        (fun s => reprStr s),
      checkEq "prompt response completes once"
        ackStep.events [.completed "1" "prompt" ack] eventsStr,
      checkEq "prompt_result surfaces promptCompleted"
        resultStep.events
        [.promptCompleted "1" (.result true .completed none)]
        eventsStr,
      checkEq "duplicate prompt_result surfaces stale"
        duplicateStep.events [.staleCompletion "1" "prompt" promptResult] eventsStr,
      checkBool "one completion and one promptCompleted"
        (completedCount "1" duplicateStep.state.events == 1
          && promptCompletedCount "1" duplicateStep.state.events == 1)
        (eventsStr duplicateStep.state.events),
      checkEq "queue keeps all three observations"
        duplicateStep.state.events
        [ .completed "1" "prompt" ack,
          .promptCompleted "1" (.result true .completed none),
          .staleCompletion "1" "prompt" promptResult ]
        eventsStr ]

private def runSS5 : IO Nat := do
  let ack ← loadFrame "response_prompt_ack_1.jsonl"
  let promptResult ← loadFrame "prompt_result_completed_1.jsonl"
  match cv5Core ack promptResult with
  | .ok assertions => report "SS5" none assertions
  | .error message => report "SS5" (some message) []

private def frameType : Frame → String
  | .ready _ _ _ _ _ => "ready"
  | .response _ _ _ _ _ _ => "response"
  | .prompt_result _ _ _ _ _ => "prompt_result"
  | .agent_start _ => "agent_start"
  | .agent_end _ _ _ _ _ _ _ => "agent_end"
  | .turn_start => "turn_start"
  | .turn_end _ _ => "turn_end"
  | .message_start _ _ => "message_start"
  | .message_update _ _ _ => "message_update"
  | .message_end _ _ => "message_end"
  | .session_settled => "session_settled"
  | .negotiate_protocol _ _ => "negotiate_protocol"
  | .prompt _ _ => "prompt"
  | .steer _ _ => "steer"
  | .follow_up _ _ => "follow_up"
  | .remove_queued_message _ _ => "remove_queued_message"
  | .promote_queued_message _ _ => "promote_queued_message"
  | .abort _ => "abort"
  | .abort_and_prompt _ _ => "abort_and_prompt"
  | .abort_and_restore_queue _ => "abort_and_restore_queue"
  | .abort_and_deliver_queue _ => "abort_and_deliver_queue"
  | .resume _ => "resume"
  | .bash _ _ => "bash"
  | .abort_bash _ => "abort_bash"
  | .get_state _ => "get_state"
  | .set_fast_mode _ _ => "set_fast_mode"
  | .set_slow_mode _ _ => "set_slow_mode"
  | .set_steering_mode _ _ => "set_steering_mode"
  | .set_follow_up_mode _ _ => "set_follow_up_mode"
  | .set_interrupt_mode _ _ => "set_interrupt_mode"
  | .set_auto_compaction _ _ => "set_auto_compaction"
  | .set_cache_warming _ _ => "set_cache_warming"
  | .set_auto_retry _ _ => "set_auto_retry"
  | .abort_retry _ => "abort_retry"
  | .set_thinking_level _ _ => "set_thinking_level"
  | .cycle_thinking_level _ => "cycle_thinking_level"
  | .get_available_thinking_levels _ => "get_available_thinking_levels"
  | .set_ask_dialog _ _ => "set_ask_dialog"
  | .new_session _ _ => "new_session"
  | .open_session _ _ => "open_session"
  | .switch_session _ _ => "switch_session"
  | .clear_context _ => "clear_context"
  | .set_session_name _ _ => "set_session_name"
  | .get_session_lease _ _ => "get_session_lease"
  | .get_subagents _ => "get_subagents"
  | .steer_subagent _ _ => "steer_subagent"
  | .cancel_subagent _ _ => "cancel_subagent"
  | .goal _ _ => "goal"
  | .set_todos _ _ => "set_todos"
  | .set_label _ _ => "set_label"
  | .set_event_filter _ _ => "set_event_filter"
  | .set_host_tools _ _ => "set_host_tools"
  | .set_host_uri_schemes _ _ => "set_host_uri_schemes"
  | .set_subagent_subscription _ _ => "set_subagent_subscription"
  | .set_model _ _ => "set_model"
  | .cycle_model _ => "cycle_model"
  | .get_available_models _ => "get_available_models"
  | .get_model_picker _ _ => "get_model_picker"
  | .get_available_commands _ => "get_available_commands"
  | .get_session_stats _ => "get_session_stats"
  | .get_messages _ => "get_messages"
  | .get_messages_page _ _ => "get_messages_page"
  | .rpc_chunk _ => "rpc_chunk"
  | .unknown_frame _ => "unknown_frame"

private def frameId? : Frame → Option String
  | .response id _ _ _ _ _ => id
  | .prompt_result id _ _ _ _ => id
  | .negotiate_protocol id _ => id
  | .prompt id _ => id
  | .steer id _ => id
  | .follow_up id _ => id
  | .remove_queued_message id _ => id
  | .promote_queued_message id _ => id
  | .abort id => id
  | .abort_and_prompt id _ => id
  | .abort_and_restore_queue id => id
  | .abort_and_deliver_queue id => id
  | .resume id => id
  | .bash id _ => id
  | .abort_bash id => id
  | .get_state id => id
  | .set_fast_mode id _ => id
  | .set_slow_mode id _ => id
  | .set_steering_mode id _ => id
  | .set_follow_up_mode id _ => id
  | .set_interrupt_mode id _ => id
  | .set_auto_compaction id _ => id
  | .set_cache_warming id _ => id
  | .set_auto_retry id _ => id
  | .abort_retry id => id
  | .set_thinking_level id _ => id
  | .cycle_thinking_level id => id
  | .get_available_thinking_levels id => id
  | .set_ask_dialog id _ => id
  | .new_session id _ => id
  | .open_session id _ => id
  | .switch_session id _ => id
  | .clear_context id => id
  | .set_session_name id _ => id
  | .get_session_lease id _ => id
  | .get_subagents id => id
  | .steer_subagent id _ => id
  | .cancel_subagent id _ => id
  | .goal id _ => id
  | .set_todos id _ => id
  | .set_label id _ => id
  | .set_event_filter id _ => id
  | .set_host_tools id _ => id
  | .set_host_uri_schemes id _ => id
  | .set_subagent_subscription id _ => id
  | .set_model id _ => id
  | .cycle_model id => id
  | .get_available_models id => id
  | .get_model_picker id _ => id
  | .get_available_commands id => id
  | .get_session_stats id => id
  | .get_messages id => id
  | .get_messages_page id _ => id
  | _ => none

private def surfacePairs : List (SessionRequest × Frame) :=
  let promptParams : PromptParams :=
    { message := "prompt-msg", images := none, streamingBehavior := none }
  let steerParams : SteerParams := { message := "steer-msg", images := none }
  let followUpParams : FollowUpParams := { message := "follow-msg", images := none }
  let removeParams : RemoveQueuedMessageParams :=
    { message := "rm-msg", queue := .steering }
  let promoteParams : PromoteQueuedMessageParams := { message := "promote-msg" }
  let aapParams : AbortAndPromptParams := { message := "aap-msg", images := none }
  let bashParams : BashParams := { command := "echo hi", excludeFromContext := none }
  let fastParams : SetFastModeParams := { enabled := true }
  let slowParams : SetSlowModeParams := { enabled := false }
  let steeringParams : SetSteeringModeParams := { mode := .all }
  let followModeParams : SetFollowUpModeParams := { mode := .oneAtATime }
  let interruptParams : SetInterruptModeParams := { mode := .immediate }
  let compactionParams : SetAutoCompactionParams := { enabled := true }
  let warmingParams : SetCacheWarmingParams := { mode := .streaming }
  let retryParams : SetAutoRetryParams := { enabled := true }
  let thinkingParams : SetThinkingLevelParams := { level := .effort .high }
  let askParams : SetAskDialogParams := { enabled := true }
  let newSessionParams : NewSessionParams :=
    { parentSession := some "parent-1", sessionId := some "session-1" }
  let openSessionParams : OpenSessionParams :=
    { sessionDir := some "dir-1", sessionId := some "session-2",
      provider := some "provider-1", modelId := some "model-1" }
  let switchParams : SwitchSessionParams :=
    { sessionPath := some "path-1", sessionId := some "session-3",
      provider := some "provider-2", modelId := some "model-2" }
  let nameParams : SetSessionNameParams := { name := "session-name" }
  let leaseParams : GetSessionLeaseParams := { sessionIds := ["lease-1", "lease-2"] }
  let steerSubagentParams : SteerSubagentParams :=
    { subagentId := "sub-1", message := "sub-msg" }
  let cancelSubagentParams : CancelSubagentParams := { subagentId := "sub-2" }
  let goalParams : GoalParams :=
    { op := .create, objective := some "objective-1", tokenBudget := some 1000 }
  let todosParams : SetTodosParams :=
    { phases := [{ name := "phase-1",
                   tasks := [{ content := "task-1", status := .pending,
                               details := none, notes := none }] }] }
  let labelParams : SetLabelParams := { entryId := "entry-1", label := some "label-1" }
  let filterParams : SetEventFilterParams := { events := some ["agent_start"] }
  let hostToolsParams : SetHostToolsParams :=
    { tools := [{ name := "tool-1", label := some "Tool 1", description := "desc-1",
                  parameters := Lean.Json.mkObj [], hidden := none, loadMode := none,
                  readsSkillUris := none }] }
  let uriSchemesParams : SetHostUriSchemesParams :=
    { schemes := [{ scheme := "scheme-1", description := some "desc-2",
                    writable := some true, immutable := some false }] }
  let subscriptionParams : SetSubagentSubscriptionParams := { level := .progress }
  let setModelParams : SetModelParams :=
    { provider := "provider-3", modelId := "model-3",
      thinkingLevel := some .auto, role := some "role-1" }
  let pickerParams : GetModelPickerParams := { query := some "query-1", limit := some 5 }
  let pageParams : GetMessagesPageParams := { cursor := some "cursor-1", limit := some 10 }
  [ (.prompt promptParams, .prompt (some "1") promptParams),
    (.steer steerParams, .steer (some "1") steerParams),
    (.follow_up followUpParams, .follow_up (some "1") followUpParams),
    (.remove_queued_message removeParams,
      .remove_queued_message (some "1") removeParams),
    (.promote_queued_message promoteParams,
      .promote_queued_message (some "1") promoteParams),
    (.abort, .abort (some "1")),
    (.abort_and_prompt aapParams, .abort_and_prompt (some "1") aapParams),
    (.abort_and_restore_queue, .abort_and_restore_queue (some "1")),
    (.abort_and_deliver_queue, .abort_and_deliver_queue (some "1")),
    (.resume, .resume (some "1")),
    (.bash bashParams, .bash (some "1") bashParams),
    (.abort_bash, .abort_bash (some "1")),
    (.get_state, .get_state (some "1")),
    (.set_fast_mode fastParams, .set_fast_mode (some "1") fastParams),
    (.set_slow_mode slowParams, .set_slow_mode (some "1") slowParams),
    (.set_steering_mode steeringParams,
      .set_steering_mode (some "1") steeringParams),
    (.set_follow_up_mode followModeParams,
      .set_follow_up_mode (some "1") followModeParams),
    (.set_interrupt_mode interruptParams,
      .set_interrupt_mode (some "1") interruptParams),
    (.set_auto_compaction compactionParams,
      .set_auto_compaction (some "1") compactionParams),
    (.set_cache_warming warmingParams,
      .set_cache_warming (some "1") warmingParams),
    (.set_auto_retry retryParams, .set_auto_retry (some "1") retryParams),
    (.abort_retry, .abort_retry (some "1")),
    (.set_thinking_level thinkingParams,
      .set_thinking_level (some "1") thinkingParams),
    (.cycle_thinking_level, .cycle_thinking_level (some "1")),
    (.get_available_thinking_levels, .get_available_thinking_levels (some "1")),
    (.set_ask_dialog askParams, .set_ask_dialog (some "1") askParams),
    (.new_session newSessionParams, .new_session (some "1") newSessionParams),
    (.open_session openSessionParams, .open_session (some "1") openSessionParams),
    (.switch_session switchParams, .switch_session (some "1") switchParams),
    (.clear_context, .clear_context (some "1")),
    (.set_session_name nameParams, .set_session_name (some "1") nameParams),
    (.get_session_lease leaseParams, .get_session_lease (some "1") leaseParams),
    (.get_subagents, .get_subagents (some "1")),
    (.steer_subagent steerSubagentParams,
      .steer_subagent (some "1") steerSubagentParams),
    (.cancel_subagent cancelSubagentParams,
      .cancel_subagent (some "1") cancelSubagentParams),
    (.goal goalParams, .goal (some "1") goalParams),
    (.set_todos todosParams, .set_todos (some "1") todosParams),
    (.set_label labelParams, .set_label (some "1") labelParams),
    (.set_event_filter filterParams, .set_event_filter (some "1") filterParams),
    (.set_host_tools hostToolsParams, .set_host_tools (some "1") hostToolsParams),
    (.set_host_uri_schemes uriSchemesParams,
      .set_host_uri_schemes (some "1") uriSchemesParams),
    (.set_subagent_subscription subscriptionParams,
      .set_subagent_subscription (some "1") subscriptionParams),
    (.set_model setModelParams, .set_model (some "1") setModelParams),
    (.cycle_model, .cycle_model (some "1")),
    (.get_available_models, .get_available_models (some "1")),
    (.get_model_picker pickerParams, .get_model_picker (some "1") pickerParams),
    (.get_available_commands, .get_available_commands (some "1")),
    (.get_session_stats, .get_session_stats (some "1")),
    (.get_messages, .get_messages (some "1")),
    (.get_messages_page pageParams, .get_messages_page (some "1") pageParams) ]

private def checkSurfaceEntry (request : SessionRequest) (expected : Frame) :
    Except String (List Assertion) := do
  let (frame, state) ← submitOk SessionDriverState.new request
  let wire := frameType expected
  pure
    [ checkBool s!"frame equality for {wire}"
        (frame == expected)
        s!"actual={encodeFrame frame} expected={encodeFrame expected}",
      checkEq s!"pendingCommands for {wire}"
        state.engine.pendingCommands [("1", wire)] (fun entries => reprStr entries),
      checkEq s!"submissions for {wire}"
        state.submissions [("1", { command := wire, status := .awaiting })]
        submissionsStr,
      checkEq s!"events empty for {wire}" state.events [] eventsStr,
      checkEq s!"frame id for {wire}" (frameId? frame) (some "1")
        (fun o => reprStr o) ]

private partial def sweepSurface :
    List (SessionRequest × Frame) → Except String (List Assertion)
  | [] => .ok []
  | (request, expected) :: rest => do
      let here ← checkSurfaceEntry request expected
      let there ← sweepSurface rest
      pure (here ++ there)

private def runSS6 : IO Nat :=
  match sweepSurface surfacePairs with
  | .ok assertions => report "SS6" none assertions
  | .error message => report "SS6" (some message) []

private def cv7Core (unknown99 noId abort1 : Frame) : Except String (List Assertion) := do
  let (_, st1) ← submitOk SessionDriverState.new .abort
  let step1 ← stepOk st1 unknown99
  let step2 ← stepOk step1.state noId
  let step3 ← stepOk step2.state abort1
  pure
    [ checkEq "unknown id response passes through"
        step1.events [.uncorrelatedFrame unknown99] eventsStr,
      checkEq "response without id passes through"
        step2.events [.uncorrelatedFrame noId] eventsStr,
      checkBool "no fabricated completion before real response"
        (completedCount "1" step2.state.events == 0
          && completedCount "99" step2.state.events == 0)
        (eventsStr step2.state.events),
      checkEq "registry still awaiting the real command"
        step2.state.submissions
        [("1", { command := "abort", status := .awaiting })] submissionsStr,
      checkEq "real completion lands after noise"
        step3.events [.completed "1" "abort" abort1] eventsStr,
      checkEq "queued events keep noise then completion"
        step3.state.events
        [ .uncorrelatedFrame unknown99,
          .uncorrelatedFrame noId,
          .completed "1" "abort" abort1 ]
        eventsStr ]

private def runSS7 : IO Nat := do
  let unknown99 ← loadFrame "response_unknown_99.jsonl"
  let noId ← loadFrame "response_noid_steer.jsonl"
  let abort1 ← loadFrame "response_abort_1.jsonl"
  match cv7Core unknown99 noId abort1 with
  | .ok assertions => report "SS7" none assertions
  | .error message => report "SS7" (some message) []

private def cv8Core (failure getState2 : Frame) : Except String (List Assertion) := do
  let promptParams : PromptParams :=
    { message := "hello", images := none, streamingBehavior := none }
  let (_, st1) ← submitOk SessionDriverState.new (.prompt promptParams)
  let failStep ← stepOk st1 failure
  let (frame2, st2) ← submitOk failStep.state .get_state
  let nextStep ← stepOk st2 getState2
  pure
    [ checkEq "failed prompt surfaces promptNotAccepted only"
        failStep.events
        [.promptNotAccepted "1" (some "rejected") (some "context_full")]
        eventsStr,
      checkBool "failed prompt emits no generic failed event"
        ((failStep.events.filter fun event =>
          match event with
          | .failed _ _ _ _ => true
          | _ => false).isEmpty)
        (eventsStr failStep.events),
      checkEq "pendingPrompts dropped after failure"
        failStep.state.engine.pendingPrompts [] promptTableStr,
      checkEq "prompt submission recorded finished"
        failStep.state.submissions
        [("1", { command := "prompt", status := .finished })] submissionsStr,
      checkEq "next command mints id 2" (frameId? frame2) (some "2")
        (fun o => reprStr o),
      checkEq "next command completes after failed prompt"
        nextStep.events [.completed "2" "get_state" getState2] eventsStr,
      checkBool "no prompt completion for failed prompt and one completion for next"
        (promptCompletedCount "1" nextStep.state.events == 0
          && completedCount "2" nextStep.state.events == 1)
        (eventsStr nextStep.state.events) ]

private def runSS8 : IO Nat := do
  let failure ← loadFrame "response_prompt_failure_1.jsonl"
  let getState2 ← loadFrame "response_get_state_2.jsonl"
  match cv8Core failure getState2 with
  | .ok assertions => report "SS8" none assertions
  | .error message => report "SS8" (some message) []

private def cv9Core (ack promptResult : Frame) : Except String (List Assertion) := do
  let params : AbortAndPromptParams := { message := "aap-msg", images := none }
  let (frame1, st1) ← submitOk SessionDriverState.new (.abort_and_prompt params)
  let ackStep ← stepOk st1 ack
  let resultStep ← stepOk ackStep.state promptResult
  let dupStep ← stepOk resultStep.state promptResult
  pure
    [ checkBool "abort_and_prompt frame equals expected"
        (frame1 == Frame.abort_and_prompt (some "1") params)
        s!"actual={encodeFrame frame1}",
      checkEq "abort_and_prompt registers pending prompt"
        st1.engine.pendingPrompts [("1", .awaitingResult)] promptTableStr,
      checkEq "abort_and_prompt registers pending command"
        st1.engine.pendingCommands [("1", "abort_and_prompt")]
        (fun entries => reprStr entries),
      checkEq "response completes abort_and_prompt"
        ackStep.events [.completed "1" "abort_and_prompt" ack] eventsStr,
      checkEq "prompt_result completes through prompt table"
        resultStep.events
        [.promptCompleted "1" (.result true .completed none)]
        eventsStr,
      checkEq "duplicate prompt_result stale names submitted command"
        dupStep.events [.staleCompletion "1" "abort_and_prompt" promptResult]
        eventsStr,
      checkBool "one completion and one promptCompleted"
        (completedCount "1" dupStep.state.events == 1
          && promptCompletedCount "1" dupStep.state.events == 1)
        (eventsStr dupStep.state.events) ]

private def runSS9 : IO Nat := do
  let ack ← loadFrame "response_abort_and_prompt_1.jsonl"
  let promptResult ← loadFrame "prompt_result_aap_1.jsonl"
  match cv9Core ack promptResult with
  | .ok assertions => report "SS9" none assertions
  | .error message => report "SS9" (some message) []

private def cv10Core (ready getState2 : Frame) : Except String (List Assertion) := do
  let fresh := SessionDriverState.new
  let readyStep ← stepOk fresh ready
  let expectedReply : Frame :=
    Frame.negotiate_protocol (some "1") { protocolVersion := 2 }
  let refusedOk :=
    match Session.step readyStep.state ready with
    | .error err => err == .engineFailed .duplicateReady
    | .ok _ => false
  let (frame2, st2) ← submitOk readyStep.state .get_state
  let responseStep ← stepOk st2 getState2
  pure
    [ checkEq "ready reply is negotiate_protocol under id 1"
        readyStep.replies [expectedReply] (fun replies =>
          replies.foldl (fun acc frame => acc ++ encodeFrame frame ++ "; ") "(empty)"),
      checkEq "ready emits no events" readyStep.events [] eventsStr,
      checkBool "duplicate ready surfaces typed engine refusal"
        refusedOk "expected error(.engineFailed .duplicateReady)",
      checkEq "pre-refusal state mints id 2 after refusal"
        (frameId? frame2) (some "2") (fun o => reprStr o),
      checkEq "state nextId reflects refusal not consuming an id"
        readyStep.state.engine.nextId 2 toString,
      checkEq "get_state completes after refusal"
        responseStep.events [.completed "2" "get_state" getState2] eventsStr ]

private def runSS10 : IO Nat := do
  let ready ← loadFrame "ready_v2_capability.jsonl"
  let getState2 ← loadFrame "response_get_state_2.jsonl"
  match cv10Core ready getState2 with
  | .ok assertions => report "SS10" none assertions
  | .error message => report "SS10" (some message) []

private inductive ScriptEntry where
  | spawn (result : Except String Unit)
  | write (result : Except String Unit)
  | read (result : Except String SessionRead)
  | closeStdin
  | terminate

private def scriptEntryName : ScriptEntry → String
  | .spawn _ => "spawn"
  | .write _ => "write"
  | .read _ => "readChunk"
  | .closeStdin => "closeStdin"
  | .terminate => "terminate"

private inductive ScriptAction where
  | spawn
  | write (bytes : ByteArray)
  | readChunk (budget : Option Nat)
  | closeStdin
  | terminate
  deriving BEq

private structure ScriptState where
  pending : List ScriptEntry
  log : List ScriptAction := []
  setupError : Option String := none

private abbrev ScriptM := ReaderT (IO.Ref ScriptState) IO

private instance : MonadState ScriptState ScriptM where
  get := fun ref => ref.get
  set := fun st ref => ref.set st
  modifyGet := fun f ref => do
    let st ← ref.get
    let (result, next) := f st
    ref.set next
    pure result

private def runScript {α : Type} (program : ScriptM α)
    (script : List ScriptEntry) : IO (α × ScriptState) := do
  let ref ← IO.mkRef ({ pending := script } : ScriptState)
  let result ← program ref
  let st ← ref.get
  pure (result, st)

private def recordActionIO (ref : IO.Ref ScriptState) (action : ScriptAction) :
    IO Unit := do
  let st ← ref.get
  ref.set { st with log := st.log ++ [action] }

private def failSetupIO (ref : IO.Ref ScriptState) (message : String) : IO Unit := do
  let st ← ref.get
  match st.setupError with
  | some _ => pure ()
  | none => ref.set { st with setupError := some message }

private def takeEntryIO (ref : IO.Ref ScriptState) (label : String) :
    IO (Option ScriptEntry) := do
  let st ← ref.get
  match st.pending with
  | [] =>
      ref.set { st with
        setupError := some
          s!"script exhausted: {label} hook was called with no scripted result" }
      pure none
  | entry :: rest =>
      ref.set { st with pending := rest }
      pure (some entry)

private def scriptInterface (ref : IO.Ref ScriptState) : HookInterface where
  push := fun _ => pure ()
  spawn := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
    recordActionIO ref .spawn
    match ← takeEntryIO ref "spawn" with
    | some (.spawn result) => pure result
    | some entry =>
        failSetupIO ref
          s!"spawn hook expected a spawn script entry, got {scriptEntryName entry}"
        pure (.error "script mismatch")
    | none => pure (.error "script exhausted"))
  write := fun bytes => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
    recordActionIO ref (.write bytes)
    match ← takeEntryIO ref "write" with
    | some (.write result) => pure result
    | some entry =>
        failSetupIO ref
          s!"write hook expected a write script entry, got {scriptEntryName entry}"
        pure (.error "script mismatch")
    | none => pure (.error "script exhausted"))
  readChunk := fun budget => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
    recordActionIO ref (.readChunk budget)
    match ← takeEntryIO ref "readChunk" with
    | some (.read result) => pure result
    | some entry =>
        failSetupIO ref
          s!"readChunk hook expected a read script entry, got {scriptEntryName entry}"
        pure (.ok .eof)
    | none => pure (.ok .eof))
  closeStdin := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
    recordActionIO ref .closeStdin
    match ← takeEntryIO ref "closeStdin" with
    | some .closeStdin => pure ()
    | some entry =>
        failSetupIO ref
          s!"closeStdin hook expected a closeStdin script entry, got {scriptEntryName entry}"
        pure ()
    | none => pure ())
  terminate := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
    recordActionIO ref .terminate
    match ← takeEntryIO ref "terminate" with
    | some .terminate => pure ()
    | some entry =>
        failSetupIO ref
          s!"terminate hook expected a terminate script entry, got {scriptEntryName entry}"
        pure ()
    | none => pure ())

private def machineRun {R : Type} (ref : IO.Ref ScriptState)
    (hooks : HookInterface)
    (machine : HookInterface →
      LeanIn.Async.CompletionOf SessionError R → IO Unit) :
    IO (Except SessionError R × ScriptState) := do
  let result ← IO.mkRef (none : Option (Except SessionError R))
  let completion : LeanIn.Async.CompletionOf SessionError R :=
    { done := fun value => result.set (some (.ok value)),
      fail := fun error => result.set (some (.error error)) }
  machine hooks completion
  let outcome ← result.get
  let state ← ref.get
  match outcome with
  | some value => pure (value, state)
  | none =>
      throw (IO.userError
        "machine returned without invoking its completion synchronously")

private def runMachine {R : Type}
    (machine : HookInterface →
      LeanIn.Async.CompletionOf SessionError R → IO Unit) :
    ScriptM (Except SessionError R) := fun ref => do
  let hooks := scriptInterface ref
  let (result, _) ← machineRun ref hooks machine
  pure result

private def handshakeM :
    ScriptM (Except SessionError SessionDriverState) :=
  runMachine (fun hooks completion => Session.handshake.run hooks completion)

private def sendM (state : SessionDriverState) (request : SessionRequest) :
    ScriptM (Except SessionError SessionDriverState) :=
  runMachine (fun hooks completion =>
    Session.send.run hooks state request completion)

private def pumpM (state : SessionDriverState) :
    ScriptM (Except SessionError (SessionPump × SessionDriverState)) :=
  runMachine (fun hooks completion => Session.pump.run hooks state completion)

private def attachM (sessionId : String) (state : SessionDriverState) :
    ScriptM (Except SessionError SessionDriverState) :=
  runMachine (fun hooks completion =>
    Session.attach.run hooks sessionId state completion)

private def teardownM (budget : Nat) (state : SessionDriverState) :
    ScriptM (Except SessionError SessionDriverState) :=
  runMachine (fun hooks completion =>
    Session.teardown.run hooks budget state completion)

private def awaitCompletionM (id : String) (state : SessionDriverState) :
    ScriptM (Except SessionError (SessionEvent × SessionDriverState)) :=
  runMachine (fun hooks completion =>
    Session.awaitCompletion.run hooks state id completion)

private def awaitEventM (predicate : SessionEvent → Bool)
    (state : SessionDriverState) :
    ScriptM (Except SessionError (SessionEvent × SessionDriverState)) :=
  runMachine (fun hooks completion =>
    Session.awaitEvent.run hooks state predicate completion)

private def awaitPromptSettlementM (id : String) (state : SessionDriverState) :
    ScriptM (Except SessionError (SessionEvent × SessionDriverState)) :=
  runMachine (fun hooks completion =>
    Session.awaitPromptSettlement.run hooks state id completion)

/-- Run one synchronous scripted hook entry through the guarded LeanIn `Task.Async`
awaitable on `hooks.push`, capturing its inner `Except IO.Error` result and throwing a
raw failure on the machine channel; a missing completion is a loud defect. -/
private def invokeScriptHook {α : Type} (hooks : HookInterface)
    (entry : LeanIn.Task.EAsync IO.Error α) : IO (Except IO.Error α) := do
  let result ← IO.mkRef (none : Option (Except IO.Error α))
  LeanIn.Async.Machine.awaitOp hooks.push entry
    (fun value => result.set (some value))
    (fun error => throw error)
  match ← result.get with
  | some outcome => pure outcome
  | none =>
      throw (IO.userError
        "scripted hook entry returned without completing synchronously")

private def machineSubstrateSmoke : IO Nat := do
  let ref ← IO.mkRef
    ({ pending :=
        [ .spawn (.ok ()),
          .read (.ok (lineRead (String.toUTF8 "ok"))) ] } : ScriptState)
  let hooks := scriptInterface ref
  let spawnResult ← invokeScriptHook hooks hooks.spawn
  let spawnOk :=
    match spawnResult with
    | .ok (.ok ()) => true
    | _ => false
  let readResult ← invokeScriptHook hooks (hooks.readChunk none)
  let readOk :=
    match readResult with
    | .ok (.ok (.chunk bytes)) => bytes == String.toUTF8 "ok" ++ ByteArray.mk #[0x0A]
    | _ => false
  let (completionResult, finalState) ← machineRun ref hooks
    (fun _ completion => completion.done (7 : Nat))
  let completionOk :=
    match completionResult with
    | .ok value => value == 7
    | .error _ => false
  let logOk := finalState.log == [.spawn, .readChunk none]
  let stateOk := finalState.setupError.isNone && finalState.pending.isEmpty
  if spawnOk && readOk && completionOk && logOk && stateOk then
    pure 0
  else
    IO.println
      s!"FAIL substrate: spawnOk={spawnOk} readOk={readOk} completionOk={completionOk} logOk={logOk} stateOk={stateOk}"
    pure 1

private def withOk {α : Type} (label : String)
    (action : ScriptM (Except SessionError α))
    (k : α → ScriptM (List Assertion)) : ScriptM (List Assertion) := do
  match ← action with
  | .error err => pure [checkBool label false s!"got error({reprStr err})"]
  | .ok value => k value

private def writeBytes (frame : Frame) : ByteArray :=
  String.toUTF8 (encodeFrame frame ++ "\n")

private def actionStr : ScriptAction → String
  | .spawn => "spawn"
  | .write bytes => s!"write({reprStr (String.fromUTF8? bytes)})"
  | .readChunk none => "readChunk none"
  | .readChunk (some budget) => s!"readChunk (some {budget})"
  | .closeStdin => "closeStdin"
  | .terminate => "terminate"

private def actionsStr (actions : List ScriptAction) : String :=
  actions.foldl (fun acc action => acc ++ actionStr action ++ "; ") "(empty)"

private def closeStdinCount (actions : List ScriptAction) : Nat :=
  (actions.filter fun action =>
    match action with
    | .closeStdin => true
    | _ => false).length

private def terminateCount (actions : List ScriptAction) : Nat :=
  (actions.filter fun action =>
    match action with
    | .terminate => true
    | _ => false).length

private def pumpStr : SessionPump → String
  | .line events replies =>
      s!"line(events={eventsStr events}, replies={replies.length})"
  | .parseError error => s!"parseError({reprStr error})"
  | .eof => "eof"

private def stateBrief (state : SessionDriverState) : String :=
  s!"stretchOpen={state.stretchOpen} tornDown={state.tornDown} settled={state.engine.settled} nextId={state.engine.nextId} pending={reprStr state.engine.pendingCommands} events={eventsStr state.events} parseErrors={reprStr state.parseErrors}"

private def sessionResultStr (result : Except SessionError SessionDriverState) : String :=
  match result with
  | .error err => s!"error({reprStr err})"
  | .ok state => s!"ok({stateBrief state})"

private def pumpResultStr
    (result : Except SessionError (SessionPump × SessionDriverState)) : String :=
  match result with
  | .error err => s!"error({reprStr err})"
  | .ok (pump, state) => s!"ok({pumpStr pump}, {stateBrief state})"

private def messageParams (message : String) : PromptParams :=
  { message := message, images := none, streamingBehavior := none }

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

private def lineBytes (frame : Frame) : ByteArray :=
  String.toUTF8 (encodeFrame frame)

private def mismatchCount (events : List SessionEvent) : Nat :=
  (events.filter fun event =>
    match event with
    | .messageMismatch .. => true
    | _ => false).length

private def isMalformedJson : WireError → Bool
  | .malformedJson detail => detail != ""
  | _ => false

private def mergeSetupErrors (states : List ScriptState) : Option String :=
  states.foldl
    (fun acc st =>
      match acc with
      | some _ => acc
      | none => st.setupError)
    none

private def runSS11 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)) ]
  let (result, st) ← runScript (handshakeM) script
  let negotiateFrame : Frame :=
    Frame.negotiate_protocol (some "1") { protocolVersion := 2 }
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes negotiateFrame),
      .readChunk none ]
  let resultAssertions : List Assertion :=
    match result with
    | .error err =>
        [checkBool "handshake succeeds" false s!"got error({reprStr err})"]
    | .ok state =>
        [ checkBool "engine records negotiation" state.engine.negotiated
            s!"negotiated={state.engine.negotiated} pending={reprStr state.engine.pendingCommands}",
          checkEq "negotiate reply correlated and consumed"
            state.engine.pendingCommands ([] : List (String × String))
            (fun entries => reprStr entries),
          checkEq "first caller id is 2 after handshake" state.engine.nextId 2 toString,
          checkEq "handshake registers no caller submissions" state.submissions
            ([] : List (String × SubmissionRecord)) submissionsStr,
          checkBool "handshake opens no stretch" (!state.stretchOpen)
            s!"stretchOpen={state.stretchOpen}",
          checkEq "negotiate response appends its completion event"
            state.events [.completed "1" "negotiate_protocol" negotiateResp]
            eventsStr,
          checkEq "handshake records no parse errors" state.parseErrors
            ([] : List WireError) (fun errs => reprStr errs) ]
  report "SS11" st.setupError
    (resultAssertions ++ [checkEq "action log" st.log expectedLog actionsStr])

private def runSS12 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let steerRespBytes ← readBytes "response_steer_3.jsonl"
  let steerResp ← loadFrame "response_steer_3.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let promptP := messageParams "start"
  let steerP : SteerParams := { message := "go", images := none }
  let promptFrame : Frame := .prompt (some "2") promptP
  let steerFrame : Frame := .steer (some "3") steerP
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .write (.ok ()),
      .read (.ok (lineRead steerRespBytes)),
      .read (.ok (lineRead promptResultBytes)) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (out1, s2) =>
          withOk "send steer while prompt in flight succeeds"
            (sendM s2 (.steer steerP)) fun s3 =>
            withOk "pump steer response succeeds" (pumpM s3)
              fun (out2, s4) =>
              withOk "pump prompt settlement succeeds"
                (pumpM s4) fun (out3, s5) => do
                let current ← get
                pure
                  [ checkBool "prompt submission opens the stretch"
                      (s1.stretchOpen && !s1.engine.settled)
                      s!"stretchOpen={s1.stretchOpen} settled={s1.engine.settled}",
                    checkEq "prompt ack completes the prompt command"
                      out1 (.line [.completed "2" "prompt" promptAck] []) pumpStr,
                    checkBool "stretch stays open after prompt ack"
                      (s2.stretchOpen && !s2.engine.settled)
                      s!"stretchOpen={s2.stretchOpen} settled={s2.engine.settled}",
                    checkBool "steer submission keeps the stretch open"
                      (s3.stretchOpen && !s3.engine.settled)
                      s!"stretchOpen={s3.stretchOpen} settled={s3.engine.settled}",
                    checkEq "steer submission registers awaiting correlation"
                      s3.submissions
                      [("2", { command := "prompt", status := .finished }),
                       ("3", { command := "steer", status := .awaiting })]
                      submissionsStr,
                    checkEq "steer response completes exactly once"
                      out2 (.line [.completed "3" "steer" steerResp] []) pumpStr,
                    checkBool "stretch stays open after steer response"
                      (s4.stretchOpen && !s4.engine.settled
                        && settledCount s4.events == 0)
                      s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled} events={eventsStr s4.events}",
                    checkEq "settle closes the stretch with prompt completion"
                      out3
                      (.line
                        [.promptCompleted "2" (.result true .completed none), .settled]
                        [])
                      pumpStr,
                    checkBool "stretch closed and engine settled"
                      (!s5.stretchOpen && s5.engine.settled)
                      s!"stretchOpen={s5.stretchOpen} settled={s5.engine.settled}",
                    checkEq "one settle observed for the stretch"
                      (settledCount s5.events) 1 toString,
                    checkBool "steer completed exactly once"
                      (completedCount "3" s5.events == 1)
                      (eventsStr s5.events),
                    checkEq "queued events keep emission order"
                      s5.events
                      [ .completed "1" "negotiate_protocol" negotiateResp,
                        .completed "2" "prompt" promptAck,
                        .completed "3" "steer" steerResp,
                        .promptCompleted "2" (.result true .completed none),
                        .settled ]
                      eventsStr,
                    checkEq "action log"
                      current.log
                      [ .spawn,
                        .readChunk none,
                        .write (writeBytes (.negotiate_protocol (some "1")
                          { protocolVersion := 2 })),
                        .readChunk none,
                        .write (writeBytes promptFrame),
                        .readChunk none,
                        .write (writeBytes steerFrame),
                        .readChunk none,
                        .readChunk none ]
                      actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS12" st.setupError assertions

private def runSS13 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let followRespBytes ← readBytes "response_follow_up_3.jsonl"
  let followResp ← loadFrame "response_follow_up_3.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let promptP := messageParams "first"
  let followP : FollowUpParams := { message := "second", images := none }
  let promptFrame : Frame := .prompt (some "2") promptP
  let followFrame : Frame := .follow_up (some "3") followP
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptResultBytes)),
      .read (.ok (lineRead followRespBytes)) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (out1, s2) =>
          withOk "send follow-up before settle succeeds"
            (sendM s2 (.follow_up followP)) fun s3 =>
            withOk "pump settled prompt result succeeds"
              (pumpM s3) fun (out4, s4) =>
              withOk "pump follow-up response succeeds"
                (pumpM s4) fun (out5, s5) => do
                let current ← get
                pure
                  [ checkEq "prompt ack completes the in-flight prompt"
                      out1 (.line [.completed "2" "prompt" promptAck] []) pumpStr,
                    checkBool "follow-up submission keeps stretch open"
                      (s3.stretchOpen && !s3.engine.settled)
                      s!"stretchOpen={s3.stretchOpen} settled={s3.engine.settled}",
                    checkEq "follow-up registered awaiting correlation"
                      s3.submissions
                      [("2", { command := "prompt", status := .finished }),
                       ("3", { command := "follow_up", status := .awaiting })]
                      submissionsStr,
                    checkEq "prompt completion and settle arrive first"
                      out4
                      (.line
                        [.promptCompleted "2" (.result true .completed none), .settled]
                        [])
                      pumpStr,
                    checkBool "follow-up has not completed before the prompt settles"
                      (completedCount "3" s4.events == 0)
                      (eventsStr s4.events),
                    checkEq "follow-up completes exactly once after the prompt"
                      out5 (.line [.completed "3" "follow_up" followResp] []) pumpStr,
                    checkEq "follow-up completion counted once"
                      (completedCount "3" s5.events) 1 toString,
                    checkBool "session settled once across follow-up activity"
                      (!s5.stretchOpen && s5.engine.settled
                        && settledCount s5.events == 1)
                      s!"stretchOpen={s5.stretchOpen} settled={s5.engine.settled} events={eventsStr s5.events}",
                    checkEq "queued events keep prompt-before-follow-up order"
                      s5.events
                      [ .completed "1" "negotiate_protocol" negotiateResp,
                        .completed "2" "prompt" promptAck,
                        .promptCompleted "2" (.result true .completed none),
                        .settled,
                        .completed "3" "follow_up" followResp ]
                      eventsStr,
                    checkEq "action log"
                      current.log
                      [ .spawn,
                        .readChunk none,
                        .write (writeBytes (.negotiate_protocol (some "1")
                          { protocolVersion := 2 })),
                        .readChunk none,
                        .write (writeBytes promptFrame),
                        .readChunk none,
                        .write (writeBytes followFrame),
                        .readChunk none,
                        .readChunk none ]
                      actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS13" st.setupError assertions

private def runSS14 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptResult2Bytes ← readBytes "prompt_result_settled_2.jsonl"
  let aapRespBytes ← readBytes "response_abort_and_prompt_3.jsonl"
  let aapResp ← loadFrame "response_abort_and_prompt_3.jsonl"
  let promptResult3Bytes ← readBytes "prompt_result_settled_3.jsonl"
  let promptP := messageParams "first"
  let aapP : AbortAndPromptParams := { message := "second", images := none }
  let promptFrame : Frame := .prompt (some "2") promptP
  let aapFrame : Frame := .abort_and_prompt (some "3") aapP
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .read (.ok (lineRead promptResult2Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead aapRespBytes)),
      .read (.ok (lineRead promptResult3Bytes)) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send first prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump first prompt ack succeeds" (pumpM s1)
          fun (_, s2) =>
          withOk "pump first settlement succeeds" (pumpM s2)
            fun (out3, s3) =>
            withOk "send abort_and_prompt opens second stretch"
              (sendM s3 (.abort_and_prompt aapP)) fun s4 =>
              withOk "pump abort_and_prompt response succeeds"
                (pumpM s4) fun (out5, s5) =>
                withOk "pump second settlement succeeds"
                  (pumpM s5) fun (out6, s6) => do
                  let current ← get
                  pure
                    [ checkEq "first stretch settles once"
                        out3
                        (.line
                          [.promptCompleted "2" (.result true .completed none), .settled]
                          [])
                        pumpStr,
                      checkBool "first stretch closed with engine settled true"
                        (!s3.stretchOpen && s3.engine.settled
                          && settledCount s3.events == 1)
                        s!"stretchOpen={s3.stretchOpen} settled={s3.engine.settled} events={eventsStr s3.events}",
                      checkBool "abort_and_prompt reopens stretch and re-arms engine settlement"
                        (s4.stretchOpen && !s4.engine.settled)
                        s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled}",
                      checkEq "abort_and_prompt registers pending prompt"
                        s4.engine.pendingPrompts
                        [("2", .completed), ("3", .awaitingResult)]
                        promptTableStr,
                      checkEq "abort_and_prompt response completes its command"
                        out5 (.line [.completed "3" "abort_and_prompt" aapResp] [])
                        pumpStr,
                      checkBool "second stretch still open before settle"
                        (s5.stretchOpen && !s5.engine.settled
                          && settledCount s5.events == 1)
                        s!"stretchOpen={s5.stretchOpen} settled={s5.engine.settled} events={eventsStr s5.events}",
                      checkEq "second stretch settles once"
                        out6
                        (.line
                          [.promptCompleted "3" (.result true .completed none), .settled]
                          [])
                        pumpStr,
                      checkBool "both stretches settled exactly once across two stretches"
                        (settledCount s6.events == 2
                          && promptCompletedCount "2" s6.events == 1
                          && promptCompletedCount "3" s6.events == 1
                          && completedCount "3" s6.events == 1)
                        (eventsStr s6.events),
                      checkBool "final state has stretch closed and engine settled"
                        (!s6.stretchOpen && s6.engine.settled)
                        s!"stretchOpen={s6.stretchOpen} settled={s6.engine.settled}",
                      checkEq "action log"
                        current.log
                        [ .spawn,
                          .readChunk none,
                          .write (writeBytes (.negotiate_protocol (some "1")
                            { protocolVersion := 2 })),
                          .readChunk none,
                          .write (writeBytes promptFrame),
                          .readChunk none,
                          .readChunk none,
                          .write (writeBytes aapFrame),
                          .readChunk none,
                          .readChunk none ]
                        actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS14" st.setupError assertions

private def runSS15 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let malformedBytes ← readBytes "malformed.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let promptP := messageParams "hello"
  let promptFrame : Frame := .prompt (some "2") promptP
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead malformedBytes)),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead malformedBytes)),
      .read (.ok (lineRead promptAckBytes)),
      .read (.ok (lineRead promptResultBytes)) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake recovers from a parse error" (handshakeM)
      fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump recovers from a parse error" (pumpM s1)
          fun (out2, s2) =>
          withOk "pump prompt ack after parse error" (pumpM s2)
            fun (out3, s3) =>
            withOk "pump prompt completion after parse error"
              (pumpM s3) fun (out4, s4) => do
              let current ← get
              let parseOutcomeOk :=
                match out2 with
                | .parseError error => isMalformedJson error
                | _ => false
              pure
                [ checkBool "handshake accumulated one malformed parse error"
                    (s0.parseErrors.length == 1
                      && s0.parseErrors.all isMalformedJson)
                    s!"parseErrors={reprStr s0.parseErrors}",
                  checkBool "handshake still negotiated after parse error"
                    (s0.engine.negotiated && s0.engine.nextId == 2)
                    s!"engine negotiated={s0.engine.negotiated} nextId={s0.engine.nextId}",
                  checkBool "pump returns parseError outcome"
                    parseOutcomeOk (pumpStr out2),
                  checkBool "pump accumulated second malformed parse error"
                    (s2.parseErrors.length == 2 && s2.parseErrors.all isMalformedJson)
                    s!"parseErrors={reprStr s2.parseErrors}",
                  checkEq "parse error leaves event queue unchanged"
                    s2.events [.completed "1" "negotiate_protocol" negotiateResp]
                    eventsStr,
                  checkBool "parse error leaves engine and stretch untouched"
                    (s2.stretchOpen
                      && s2.engine.pendingCommands == [("2", "prompt")])
                    s!"events={eventsStr s2.events} stretchOpen={s2.stretchOpen} pending={reprStr s2.engine.pendingCommands}",
                  checkEq "next line completes prompt after parse error"
                    out3 (.line [.completed "2" "prompt" promptAck] []) pumpStr,
                  checkEq "prompt result settles after parse error"
                    out4
                    (.line
                      [.promptCompleted "2" (.result true .completed none), .settled]
                      [])
                    pumpStr,
                  checkBool "stretch closes after recovered intake"
                    (!s4.stretchOpen && s4.engine.settled
                      && settledCount s4.events == 1)
                    s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled}",
                  checkEq "action log"
                    current.log
                    [ .spawn,
                      .readChunk none,
                      .readChunk none,
                      .write (writeBytes (.negotiate_protocol (some "1")
                        { protocolVersion := 2 })),
                      .readChunk none,
                      .write (writeBytes promptFrame),
                      .readChunk none,
                      .readChunk none,
                      .readChunk none ]
                    actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS15" st.setupError assertions

private def runSS16 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let readyFrame ← loadFrame "ready_v2_capability.jsonl"
  let negotiateBytes := writeBytes (.negotiate_protocol (some "1")
    { protocolVersion := 2 })
  let getStateBytes := writeBytes (.get_state (some "1"))
  let postReady : SessionDriverState :=
    match Session.step SessionDriverState.new readyFrame with
    | .ok stepped => stepped.state
    | .error _ => SessionDriverState.new

  let script1 : List ScriptEntry := [.spawn (.error "exec failed")]
  let (r1, st1) ← runScript (handshakeM) script1

  let script2 : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.error "broken pipe") ]
  let (r2, st2) ← runScript (handshakeM) script2

  let script3 : List ScriptEntry := [.read (.error "read broke")]
  let (r3, st3) ← runScript (pumpM SessionDriverState.new) script3

  let script4 : List ScriptEntry := [.read (.ok .timedOut)]
  let (r4, st4) ← runScript (pumpM SessionDriverState.new) script4

  let script5 : List ScriptEntry := [.read (.ok .eof)]
  let (r5, st5) ← runScript (pumpM SessionDriverState.new) script5

  let script6 : List ScriptEntry := [.read (.ok (lineRead readyBytes))]
  let (r6, st6) ← runScript (pumpM postReady) script6

  let script7 : List ScriptEntry := [.write (.error "pipe closed")]
  let (r7, st7) ← runScript
    (sendM SessionDriverState.new .get_state) script7

  let script8 : List ScriptEntry :=
    [ .read (.ok (lineRead readyBytes)),
      .write (.error "reply write failed") ]
  let (r8, st8) ← runScript (pumpM SessionDriverState.new) script8

  let spawnFailureOk :=
    match r1 with
    | .error (.spawnFailed "exec failed") => true
    | _ => false
  let writeFailureOk :=
    match r2 with
    | .error (.writeFailed "broken pipe") => true
    | _ => false
  let readFailureOk :=
    match r3 with
    | .error (.readFailed "read broke") => true
    | _ => false
  let timeoutFailureOk :=
    match r4 with
    | .error (.readFailed "read hook returned timedOut for an unarmed read") => true
    | _ => false
  let eofOk :=
    match r5 with
    | .ok (.eof, state) => state == SessionDriverState.new
    | _ => false
  let engineFailureOk :=
    match r6 with
    | .error (.engineFailed .duplicateReady) => true
    | _ => false
  let sendWriteFailureOk :=
    match r7 with
    | .error (.writeFailed "pipe closed") => true
    | _ => false
  let pumpWriteFailureOk :=
    match r8 with
    | .error (.writeFailed "reply write failed") => true
    | _ => false
  let assertions : List Assertion :=
    [ checkBool "spawn failure surfaces spawnFailed" spawnFailureOk
        (sessionResultStr r1),
      checkEq "spawn failure action log" st1.log [.spawn] actionsStr,
      checkBool "handshake write failure surfaces writeFailed" writeFailureOk
        (sessionResultStr r2),
      checkEq "handshake write failure action log" st2.log
        [.spawn, .readChunk none, .write negotiateBytes] actionsStr,
      checkBool "pump read failure surfaces readFailed" readFailureOk
        (pumpResultStr r3),
      checkEq "pump read failure action log" st3.log [.readChunk none] actionsStr,
      checkBool "pump unarmed timeout surfaces readFailed" timeoutFailureOk
        (pumpResultStr r4),
      checkBool "pump eof returns eof with unchanged state" eofOk
        (pumpResultStr r5),
      checkEq "pump eof action log" st5.log [.readChunk none] actionsStr,
      checkBool "pump fatal engine refusal surfaces engineFailed" engineFailureOk
        (pumpResultStr r6),
      checkEq "pump engine refusal action log" st6.log [.readChunk none] actionsStr,
      checkBool "send write failure surfaces writeFailed" sendWriteFailureOk
        (sessionResultStr r7),
      checkEq "send write failure action log" st7.log
        [.write getStateBytes] actionsStr,
      checkBool "pump reply write failure surfaces writeFailed" pumpWriteFailureOk
        (pumpResultStr r8),
      checkEq "pump reply write failure action log" st8.log
        [.readChunk none, .write negotiateBytes] actionsStr ]
  report "SS16" (mergeSetupErrors [st1, st2, st3, st4, st5, st6, st7, st8])
    assertions

private def runSS17 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptP := messageParams "hello"
  let promptFrame : Frame := .prompt (some "2") promptP
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()) ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 => do
        let before ← get
        match ← teardownM budget s1 with
        | .error err =>
            let after ← get
            let refusedTyped :=
              match err with
              | .teardownWithOpenStretch => true
              | _ => false
            pure
              [ checkBool "teardown with open stretch refuses typed"
                  refusedTyped (sessionResultStr (.error err)),
                checkEq "refusal performs no hook calls" after.log before.log actionsStr,
                checkEq "refusal action log has no closeStdin or terminate"
                  after.log expectedLog actionsStr,
                checkEq "closeStdin not called during refusal"
                  (closeStdinCount after.log) 0 toString,
                checkEq "terminate not called during refusal"
                  (terminateCount after.log) 0 toString,
                checkBool "state unchanged: stretch open, not torn down, unsettled"
                  (s1.stretchOpen && !s1.tornDown && !s1.engine.settled)
                  s!"stretchOpen={s1.stretchOpen} tornDown={s1.tornDown} settled={s1.engine.settled}",
                checkEq "state unchanged: pending prompt still registered"
                  s1.engine.pendingCommands [("2", "prompt")]
                  (fun entries => reprStr entries),
                checkEq "state unchanged: events untouched"
                  s1.events [.completed "1" "negotiate_protocol" negotiateResp]
                  eventsStr ]
        | .ok _ =>
            pure [checkBool "teardown with open stretch must refuse" false
              "got ok state"]
  let (assertions, st) ← runScript program script
  report "SS17" st.setupError assertions

private def runSS18 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let followRespBytes ← readBytes "response_follow_up_3.jsonl"
  let followResp ← loadFrame "response_follow_up_3.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let malformedBytes ← readBytes "malformed.jsonl"
  let promptP := messageParams "first"
  let followP : FollowUpParams := { message := "second", images := none }
  let promptFrame : Frame := .prompt (some "2") promptP
  let followFrame : Frame := .follow_up (some "3") followP
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptResultBytes)),
      .closeStdin,
      .read (.ok (lineRead followRespBytes)),
      .read (.ok (lineRead malformedBytes)),
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame),
      .readChunk none,
      .write (writeBytes followFrame),
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .readChunk (some budget),
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (_, s2) =>
          withOk "send follow-up succeeds"
            (sendM s2 (.follow_up followP)) fun s3 =>
            withOk "pump prompt settlement succeeds" (pumpM s3)
              fun (_, s4) =>
              withOk "teardown after settle succeeds"
                (teardownM budget s4) fun torn => do
                let secondResult ← teardownM budget torn
                let secondRefused :=
                  match secondResult with
                  | .error (.teardownAfterTeardown) => true
                  | _ => false
                let submitRefused :=
                  match Session.submit torn .get_state with
                  | .error (.submissionAfterTeardown) => true
                  | _ => false
                let sendResult ← sendM torn .get_state
                let sendRefused :=
                  match sendResult with
                  | .error (.submissionAfterTeardown) => true
                  | _ => false
                let current ← get
                let parseErrorsOk :=
                  torn.parseErrors.length == 1 && torn.parseErrors.all isMalformedJson
                pure
                  [ checkBool "stretch closed before teardown"
                      (!s4.stretchOpen && s4.engine.settled)
                      s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled}",
                    checkBool "teardown returns torn down state"
                      (torn.tornDown && !torn.stretchOpen)
                      s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                    checkEq "drain line processed and follow-up completed once"
                      torn.events
                      [ .completed "1" "negotiate_protocol" negotiateResp,
                        .completed "2" "prompt" promptAck,
                        .promptCompleted "2" (.result true .completed none),
                        .settled,
                        .completed "3" "follow_up" followResp ]
                      eventsStr,
                    checkEq "follow-up completion counted exactly once"
                      (completedCount "3" torn.events) 1 toString,
                    checkBool "drain parse error accumulated"
                      parseErrorsOk s!"parseErrors={reprStr torn.parseErrors}",
                    checkEq "action log closes stdin, drains armed, terminates"
                      current.log expectedLog actionsStr,
                    checkEq "closeStdin called once" (closeStdinCount current.log) 1
                      toString,
                    checkEq "terminate called exactly once" (terminateCount current.log) 1
                      toString,
                    checkBool "second teardown refused typed with no hook call"
                      secondRefused (sessionResultStr secondResult),
                    checkBool "submit after teardown refused typed" submitRefused
                      "expected error(submissionAfterTeardown)",
                    checkBool "send after teardown refused typed" sendRefused
                      (sessionResultStr sendResult),
                    checkEq "action log unchanged by refusals"
                      current.log expectedLog actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS18" st.setupError assertions

private def runSS19 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let promptP := messageParams "hello"
  let promptFrame : Frame := .prompt (some "2") promptP
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .read (.ok (lineRead promptResultBytes)),
      .closeStdin,
      .read (.ok .timedOut),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame),
      .readChunk none,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (_, s2) =>
          withOk "pump prompt settlement succeeds" (pumpM s2)
            fun (_, s3) => do
            match ← teardownM budget s3 with
            | .error err =>
                let current ← get
                let timedOutTyped :=
                  match err with
                  | .shutdownDeadlineExpired => true
                  | _ => false
                pure
                  [ checkBool "armed drain timeout surfaces typed"
                      timedOutTyped (sessionResultStr (.error err)),
                    checkEq "timeout action log closes stdin, drains armed, terminates"
                      current.log expectedLog actionsStr,
                    checkEq "terminate called exactly once on timeout"
                      (terminateCount current.log) 1 toString,
                    checkBool "caller state unchanged: settled, not torn down"
                      (!s3.stretchOpen && s3.engine.settled && !s3.tornDown)
                      s!"stretchOpen={s3.stretchOpen} settled={s3.engine.settled} tornDown={s3.tornDown}" ]
            | .ok _ =>
                pure [checkBool "drain timeout must fail" false "got ok state"]
  let (assertions, st) ← runScript program script
  report "SS19" st.setupError assertions

private def runSS20 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let readyFrame ← loadFrame "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateBytes :=
    writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })
  let budget := 5000

  let scriptA : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .closeStdin,
      .read (.error "read broke"),
      .terminate ]
  let programA : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 => do
      match ← teardownM budget s0 with
      | .error err =>
          let readFailedOk :=
            match err with
            | .readFailed "read broke" => true
            | _ => false
          pure [checkBool "drain read failure surfaces readFailed" readFailedOk
            (sessionResultStr (.error err))]
      | .ok _ =>
          pure [checkBool "drain read failure must fail" false "got ok state"]
  let (assertionsA, stA) ← runScript programA scriptA

  let scriptB : List ScriptEntry :=
    [ .closeStdin,
      .read (.ok (lineRead readyBytes)),
      .write (.error "reply write failed"),
      .terminate ]
  let programB : ScriptM (List Assertion) := do
    match ← teardownM budget SessionDriverState.new with
    | .error err =>
        let writeFailedOk :=
          match err with
          | .writeFailed "reply write failed" => true
          | _ => false
        pure [checkBool "drain reply write failure surfaces writeFailed" writeFailedOk
          (sessionResultStr (.error err))]
    | .ok _ =>
        pure [checkBool "drain reply write failure must fail" false "got ok state"]
  let (assertionsB, stB) ← runScript programB scriptB

  let postReady : SessionDriverState :=
    match Session.step SessionDriverState.new readyFrame with
    | .ok stepped => stepped.state
    | .error _ => SessionDriverState.new
  let scriptC : List ScriptEntry :=
    [ .closeStdin,
      .read (.ok (lineRead readyBytes)),
      .terminate ]
  let programC : ScriptM (List Assertion) := do
    match ← teardownM budget postReady with
    | .error err =>
        let engineFailedOk :=
          match err with
          | .engineFailed .duplicateReady => true
          | _ => false
        pure [checkBool "drain engine refusal surfaces engineFailed"
          engineFailedOk (sessionResultStr (.error err))]
    | .ok _ =>
        pure [checkBool "drain engine refusal must fail" false "got ok state"]
  let (assertionsC, stC) ← runScript programC scriptC

  let logA : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write negotiateBytes,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let logB : List ScriptAction :=
    [ .closeStdin,
      .readChunk (some budget),
      .write negotiateBytes,
      .terminate ]
  let logC : List ScriptAction :=
    [ .closeStdin,
      .readChunk (some budget),
      .terminate ]
  report "SS20" (mergeSetupErrors [stA, stB, stC])
    (assertionsA ++ assertionsB ++ assertionsC ++
      [ checkEq "fatal drain read action log" stA.log logA actionsStr,
        checkEq "fatal drain write action log" stB.log logB actionsStr,
        checkEq "fatal drain engine action log" stC.log logC actionsStr,
        checkEq "terminate once on read failure" (terminateCount stA.log) 1 toString,
        checkEq "terminate once on write failure" (terminateCount stB.log) 1 toString,
        checkEq "terminate once on engine failure" (terminateCount stC.log) 1 toString ])

private def runSS21 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptFailureBytes ← readBytes "response_prompt_failure_2.jsonl"
  let promptP := messageParams "hello"
  let promptFrame : Frame := .prompt (some "2") promptP
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptFailureBytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let prefixLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame) ]
  let finalLog : List ScriptAction :=
    prefixLog ++
      [ .readChunk none,
        .closeStdin,
        .readChunk (some budget),
        .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 => do
        let before ← get
        let midResult ← teardownM budget s1
        let after ← get
        let midRefused :=
          match midResult with
          | .error (.teardownWithOpenStretch) => true
          | _ => false
        withOk "pump prompt failure succeeds" (pumpM s1)
          fun (out, s2) =>
          withOk "teardown after rejected prompt succeeds"
            (teardownM budget s2) fun torn => do
            let current ← get
            let postSubmitRefused :=
              match Session.submit torn .get_state with
              | .error (.submissionAfterTeardown) => true
              | _ => false
            pure
              [ checkBool "mid teardown with open stretch refuses typed"
                  midRefused (sessionResultStr midResult),
                checkEq "mid refusal performs no hook calls"
                  after.log before.log actionsStr,
                checkEq "mid refusal closeStdin count"
                  (closeStdinCount after.log) 0 toString,
                checkEq "mid refusal terminate count"
                  (terminateCount after.log) 0 toString,
                checkEq "prompt failure surfaces promptNotAccepted only"
                  out
                  (.line
                    [.promptNotAccepted "2" (some "rejected") (some "context_full")]
                    [])
                  pumpStr,
                checkBool "rejected sole prompt closes the stretch"
                  (!s2.stretchOpen && s2.stretchOpeners == []
                    && !s2.engine.settled)
                  s!"stretchOpen={s2.stretchOpen} openers={reprStr s2.stretchOpeners} settled={s2.engine.settled}",
                checkBool "teardown succeeds after prompt failure"
                  (torn.tornDown && !torn.stretchOpen)
                  s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                checkEq "queued events keep prompt failure after negotiation"
                  torn.events
                  [ .completed "1" "negotiate_protocol" negotiateResp,
                    .promptNotAccepted "2" (some "rejected") (some "context_full") ]
                  eventsStr,
                checkEq "action log" current.log finalLog actionsStr,
                checkEq "closeStdin called once"
                  (closeStdinCount current.log) 1 toString,
                checkEq "terminate called once"
                  (terminateCount current.log) 1 toString,
                checkBool "post-teardown submit refused typed" postSubmitRefused
                  "expected error(submissionAfterTeardown)" ]
  let (assertions, st) ← runScript program script
  report "SS21" st.setupError assertions

private def runSS22 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptFailure2Bytes ← readBytes "response_prompt_failure_2.jsonl"
  let promptFailure3Bytes ← readBytes "response_prompt_failure_3.jsonl"
  let steerFailure4Bytes ← readBytes "response_steer_4.jsonl"
  let promptA := messageParams "first"
  let promptB := messageParams "second"
  let steerP : SteerParams := { message := "go", images := none }
  let promptAFrame : Frame := .prompt (some "2") promptA
  let promptBFrame : Frame := .prompt (some "3") promptB
  let steerFrame : Frame := .steer (some "4") steerP
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .write (.ok ()),
      .read (.ok (lineRead promptFailure3Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead steerFailure4Bytes)),
      .read (.ok (lineRead promptFailure2Bytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptAFrame),
      .write (writeBytes promptBFrame),
      .readChunk none,
      .write (writeBytes steerFrame),
      .readChunk none,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt A succeeds"
        (sendM s0 (.prompt promptA)) fun s1 =>
        withOk "send prompt B succeeds"
          (sendM s1 (.prompt promptB)) fun s2 =>
          withOk "pump prompt B failure succeeds" (pumpM s2)
            fun (out3, s3) => do
            let beforeFirst ← get
            let firstTeardown ← teardownM budget s3
            let afterFirst ← get
            let firstRefused :=
              match firstTeardown with
              | .error (.teardownWithOpenStretch) => true
              | _ => false
            withOk "send steer succeeds"
              (sendM s3 (.steer steerP)) fun s4 =>
              withOk "pump steer failure succeeds" (pumpM s4)
                fun (out5, s5) => do
                let beforeSecond ← get
                let secondTeardown ← teardownM budget s5
                let afterSecond ← get
                let secondRefused :=
                  match secondTeardown with
                  | .error (.teardownWithOpenStretch) => true
                  | _ => false
                withOk "pump prompt A failure succeeds"
                  (pumpM s5) fun (out6, s6) =>
                  withOk "teardown after last opener failure succeeds"
                    (teardownM budget s6) fun torn => do
                    let current ← get
                    pure
                      [ checkBool "two prompts under one stretch: open, unsettled, both openers"
                          (s2.stretchOpen && !s2.engine.settled
                            && s2.stretchOpeners == ["2", "3"])
                          s!"stretchOpen={s2.stretchOpen} settled={s2.engine.settled} openers={reprStr s2.stretchOpeners}",
                        checkEq "prompt B failure surfaces promptNotAccepted only"
                          out3
                          (.line
                            [.promptNotAccepted "3" (some "rejected")
                              (some "context_full")] [])
                          pumpStr,
                        checkBool "B failure leaves stretch open with A outstanding"
                          (s3.stretchOpen && s3.stretchOpeners == ["2"])
                          s!"stretchOpen={s3.stretchOpen} openers={reprStr s3.stretchOpeners}",
                        checkBool "teardown refuses while A is outstanding"
                          firstRefused (sessionResultStr firstTeardown),
                        checkEq "first refusal performs no hook calls"
                          afterFirst.log beforeFirst.log actionsStr,
                        checkBool "steer leaves stretch untouched"
                          (s4.stretchOpen && s4.stretchOpeners == ["2"])
                          s!"stretchOpen={s4.stretchOpen} openers={reprStr s4.stretchOpeners}",
                        checkEq "steer failure surfaces failed for its own command"
                          out5
                          (.line
                            [.failed "steer" "4" (some "busy") (some "session_busy")]
                            [])
                          pumpStr,
                        checkBool "non-opener failure leaves stretch open"
                          (s5.stretchOpen && s5.stretchOpeners == ["2"])
                          s!"stretchOpen={s5.stretchOpen} openers={reprStr s5.stretchOpeners}",
                        checkBool "teardown refuses after non-opener failure"
                          secondRefused (sessionResultStr secondTeardown),
                        checkEq "second refusal performs no hook calls"
                          afterSecond.log beforeSecond.log actionsStr,
                        checkEq "prompt A failure surfaces promptNotAccepted only"
                          out6
                          (.line
                            [.promptNotAccepted "2" (some "rejected")
                              (some "context_full")] [])
                          pumpStr,
                        checkBool "last opener failure closes the stretch"
                          (!s6.stretchOpen && s6.stretchOpeners == [])
                          s!"stretchOpen={s6.stretchOpen} openers={reprStr s6.stretchOpeners}",
                        checkBool "teardown succeeds after last opener failure"
                          (torn.tornDown && !torn.stretchOpen)
                          s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                        checkEq "queued events keep failure order"
                          torn.events
                          [ .completed "1" "negotiate_protocol" negotiateResp,
                            .promptNotAccepted "3" (some "rejected")
                              (some "context_full"),
                            .failed "steer" "4" (some "busy") (some "session_busy"),
                            .promptNotAccepted "2" (some "rejected")
                              (some "context_full") ]
                          eventsStr,
                        checkEq "action log" current.log expectedLog actionsStr,
                        checkEq "closeStdin called once"
                          (closeStdinCount current.log) 1 toString,
                        checkEq "terminate called once"
                          (terminateCount current.log) 1 toString ]
  let (assertions, st) ← runScript program script
  report "SS22" st.setupError assertions

private def runSS23 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAck2Bytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck2 ← loadFrame "response_prompt_ack_2.jsonl"
  let abortRespBytes ← readBytes "response_abort_3.jsonl"
  let abortResp ← loadFrame "response_abort_3.jsonl"
  let abortedSettledBytes ← readBytes "prompt_result_aborted_settled_2.jsonl"
  let promptAck4Bytes ← readBytes "response_prompt_ack_4.jsonl"
  let promptAck4 ← loadFrame "response_prompt_ack_4.jsonl"
  let promptResult4Bytes ← readBytes "prompt_result_settled_4.jsonl"
  let promptP1 := messageParams "first"
  let promptP2 := messageParams "second"
  let promptFrame2 : Frame := .prompt (some "2") promptP1
  let abortFrame3 : Frame := .abort (some "3")
  let promptFrame4 : Frame := .prompt (some "4") promptP2
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAck2Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead abortRespBytes)),
      .read (.ok (lineRead abortedSettledBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAck4Bytes)),
      .read (.ok (lineRead promptResult4Bytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame2),
      .readChunk none,
      .write (writeBytes abortFrame3),
      .readChunk none,
      .readChunk none,
      .write (writeBytes promptFrame4),
      .readChunk none,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP1)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (out2, s2) =>
          withOk "send abort mid-cycle succeeds"
            (sendM s2 .abort) fun s3 =>
            withOk "pump abort response succeeds" (pumpM s3)
              fun (out4, s4) =>
              withOk "pump aborted settled result succeeds"
                (pumpM s4) fun (out5, s5) =>
                withOk "send next prompt after abort succeeds"
                  (sendM s5 (.prompt promptP2)) fun s6 =>
                  withOk "pump next prompt ack succeeds"
                    (pumpM s6) fun (out7, s7) =>
                    withOk "pump next prompt settlement succeeds"
                      (pumpM s7) fun (out8, s8) =>
                      withOk "teardown after final settle succeeds"
                        (teardownM budget s8) fun torn => do
                        let current ← get
                        pure
                          [ checkBool "prompt submission opens the stretch"
                              (s1.stretchOpen && !s1.engine.settled
                                && s1.stretchOpeners == ["2"])
                              s!"stretchOpen={s1.stretchOpen} settled={s1.engine.settled} openers={reprStr s1.stretchOpeners}",
                            checkEq "prompt ack completes the prompt command"
                              out2 (.line [.completed "2" "prompt" promptAck2] [])
                              pumpStr,
                            checkBool "abort submission keeps the stretch open"
                              (s3.stretchOpen && !s3.engine.settled
                                && s3.stretchOpeners == ["2"])
                              s!"stretchOpen={s3.stretchOpen} settled={s3.engine.settled} openers={reprStr s3.stretchOpeners}",
                            checkEq "abort submission registers awaiting correlation"
                              s3.submissions
                              [("2", { command := "prompt", status := .finished }),
                               ("3", { command := "abort", status := .awaiting })]
                              submissionsStr,
                            checkEq "abort response completes abort exactly once"
                              out4 (.line [.completed "3" "abort" abortResp] [])
                              pumpStr,
                            checkBool "abort response leaves the stretch open pending settlement"
                              (s4.stretchOpen && !s4.engine.settled
                                && s4.stretchOpeners == ["2"])
                              s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled} openers={reprStr s4.stretchOpeners}",
                            checkEq "aborted settled prompt_result closes the stretch"
                              out5
                              (.line
                                [.promptCompleted "2" (.result true .aborted none),
                                 .settled] [])
                              pumpStr,
                            checkBool "abort settlement closes stretch and clears openers"
                              (!s5.stretchOpen && s5.engine.settled
                                && s5.stretchOpeners == [])
                              s!"stretchOpen={s5.stretchOpen} settled={s5.engine.settled} openers={reprStr s5.stretchOpeners}",
                            checkBool "next prompt reopens the stretch and re-arms settlement"
                              (s6.stretchOpen && !s6.engine.settled
                                && s6.stretchOpeners == ["4"])
                              s!"stretchOpen={s6.stretchOpen} settled={s6.engine.settled} openers={reprStr s6.stretchOpeners}",
                            checkEq "next prompt ack completes after abort"
                              out7
                              (.line [.completed "4" "prompt" promptAck4] [])
                              pumpStr,
                            checkEq "next prompt settles once after abort"
                              out8
                              (.line
                                [.promptCompleted "4" (.result true .completed none),
                                 .settled] [])
                              pumpStr,
                            checkBool "abort and both prompts completed exactly once; two settles"
                              (completedCount "3" s8.events == 1
                                && promptCompletedCount "2" s8.events == 1
                                && promptCompletedCount "4" s8.events == 1
                                && completedCount "2" s8.events == 1
                                && completedCount "4" s8.events == 1
                                && settledCount s8.events == 2)
                              (eventsStr s8.events),
                            checkEq "queued events keep unlock order"
                              s8.events
                              [ .completed "1" "negotiate_protocol" negotiateResp,
                                .completed "2" "prompt" promptAck2,
                                .completed "3" "abort" abortResp,
                                .promptCompleted "2" (.result true .aborted none),
                                .settled,
                                .completed "4" "prompt" promptAck4,
                                .promptCompleted "4" (.result true .completed none),
                                .settled ]
                              eventsStr,
                            checkBool "teardown succeeds after abort and next prompt settle"
                              (torn.tornDown && !torn.stretchOpen)
                              s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                            checkEq "action log" current.log expectedLog actionsStr,
                            checkEq "closeStdin called once"
                              (closeStdinCount current.log) 1 toString,
                            checkEq "terminate called once"
                              (terminateCount current.log) 1 toString ]
  let (assertions, st) ← runScript program script
  report "SS23" st.setupError assertions

private def runSS24 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let bashRespBytes ← readBytes "response_bash_cancelled_2.jsonl"
  let bashResp ← loadFrame "response_bash_cancelled_2.jsonl"
  let abortBashRespBytes ← readBytes "response_abort_bash_3.jsonl"
  let abortBashResp ← loadFrame "response_abort_bash_3.jsonl"
  let getStateRespBytes ← readBytes "response_get_state_4.jsonl"
  let getStateResp ← loadFrame "response_get_state_4.jsonl"
  let bashParams : BashParams :=
    { command := "sleep 60", excludeFromContext := some true }
  let bashFrame : Frame := .bash (some "2") bashParams
  let abortBashFrame : Frame := .abort_bash (some "3")
  let getStateFrame : Frame := .get_state (some "4")
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .write (.ok ()),
      .read (.ok (lineRead abortBashRespBytes)),
      .read (.ok (lineRead bashRespBytes)),
      .read (.ok (lineRead bashRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead getStateRespBytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes bashFrame),
      .write (writeBytes abortBashFrame),
      .readChunk none,
      .readChunk none,
      .readChunk none,
      .write (writeBytes getStateFrame),
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send bash succeeds"
        (sendM s0 (.bash bashParams)) fun s1 =>
        withOk "send abort_bash mid-flight succeeds"
          (sendM s1 .abort_bash) fun s2 =>
          withOk "pump abort_bash response succeeds" (pumpM s2)
            fun (out3, s3) =>
            withOk "pump cancelled bash response succeeds" (pumpM s3)
              fun (out4, s4) =>
              withOk "pump duplicate bash response succeeds" (pumpM s4)
                fun (out5, s5) =>
                withOk "send get_state after cancel succeeds"
                  (sendM s5 .get_state) fun s6 =>
                  withOk "pump get_state response succeeds" (pumpM s6)
                    fun (out7, s7) =>
                    withOk "teardown after bash cancel succeeds"
                      (teardownM budget s7) fun torn => do
                      let current ← get
                      pure
                        [ checkBool "bash submission registers awaiting correlation without opening a stretch"
                            (!s1.stretchOpen
                              && s1.submissions == [("2", { command := "bash", status := .awaiting })])
                            s!"stretchOpen={s1.stretchOpen} submissions={submissionsStr s1.submissions}",
                          checkEq "bash and abort_bash registered under one pending table"
                            s2.engine.pendingCommands
                            [("2", "bash"), ("3", "abort_bash")]
                            (fun entries => reprStr entries),
                          checkEq "abort_bash response completes abort_bash once"
                            out3 (.line [.completed "3" "abort_bash" abortBashResp] [])
                            pumpStr,
                          checkBool "bash still awaiting after abort_bash response"
                            (s3.submissions
                              == [("2", { command := "bash", status := .awaiting }),
                                  ("3", { command := "abort_bash", status := .finished })])
                            (submissionsStr s3.submissions),
                          checkEq "cancelled bash response completes bash once"
                            out4 (.line [.completed "2" "bash" bashResp] []) pumpStr,
                          checkEq "duplicate bash response surfaces stale"
                            out5
                            (.line [.staleCompletion "2" "bash" bashResp] [])
                            pumpStr,
                          checkBool "bash and abort_bash completed exactly once"
                            (completedCount "2" s5.events == 1
                              && completedCount "3" s5.events == 1)
                            (eventsStr s5.events),
                          checkEq "both submissions terminal after cancellation"
                            s5.submissions
                            [("2", { command := "bash", status := .finished }),
                             ("3", { command := "abort_bash", status := .finished })]
                            submissionsStr,
                          checkEq "next command completes after bash cancel"
                            out7
                            (.line [.completed "4" "get_state" getStateResp] [])
                            pumpStr,
                          checkBool "bash cancel never opens a stretch or settles"
                            (!s7.stretchOpen && settledCount s7.events == 0)
                            s!"stretchOpen={s7.stretchOpen} events={eventsStr s7.events}",
                          checkEq "queued events keep emission order"
                            s7.events
                            [ .completed "1" "negotiate_protocol" negotiateResp,
                              .completed "3" "abort_bash" abortBashResp,
                              .completed "2" "bash" bashResp,
                              .staleCompletion "2" "bash" bashResp,
                              .completed "4" "get_state" getStateResp ]
                            eventsStr,
                          checkBool "teardown succeeds after bash cancellation"
                            (torn.tornDown && !torn.stretchOpen)
                            s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                          checkEq "action log" current.log expectedLog actionsStr,
                          checkEq "closeStdin called once"
                            (closeStdinCount current.log) 1 toString,
                          checkEq "terminate called once"
                            (terminateCount current.log) 1 toString ]
  let (assertions, st) ← runScript program script
  report "SS24" st.setupError assertions

private def runSS25 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let restoreRespBytes ← readBytes "response_abort_and_restore_queue_2.jsonl"
  let restoreResp ← loadFrame "response_abort_and_restore_queue_2.jsonl"
  let deliverRespBytes ← readBytes "response_abort_and_deliver_queue_3.jsonl"
  let deliverResp ← loadFrame "response_abort_and_deliver_queue_3.jsonl"
  let cancelRespBytes ← readBytes "response_cancel_subagent_4.jsonl"
  let cancelResp ← loadFrame "response_cancel_subagent_4.jsonl"
  let cancelParams : CancelSubagentParams := { subagentId := "sub-1" }
  let restoreFrame : Frame := .abort_and_restore_queue (some "2")
  let deliverFrame : Frame := .abort_and_deliver_queue (some "3")
  let cancelFrame : Frame := .cancel_subagent (some "4") cancelParams
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .write (.ok ()),
      .write (.ok ()),
      .read (.ok (lineRead cancelRespBytes)),
      .read (.ok (lineRead restoreRespBytes)),
      .read (.ok (lineRead deliverRespBytes)),
      .read (.ok (lineRead restoreRespBytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes restoreFrame),
      .write (writeBytes deliverFrame),
      .write (writeBytes cancelFrame),
      .readChunk none,
      .readChunk none,
      .readChunk none,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send abort_and_restore_queue succeeds"
        (sendM s0 .abort_and_restore_queue) fun s1 =>
        withOk "send abort_and_deliver_queue succeeds"
          (sendM s1 .abort_and_deliver_queue) fun s2 =>
          withOk "send cancel_subagent succeeds"
            (sendM s2 (.cancel_subagent cancelParams)) fun s3 =>
            withOk "pump cancel_subagent response succeeds" (pumpM s3)
              fun (out4, s4) =>
              withOk "pump restore queue response succeeds" (pumpM s4)
                fun (out5, s5) =>
                withOk "pump deliver queue response succeeds" (pumpM s5)
                  fun (out6, s6) =>
                  withOk "pump duplicate restore response succeeds" (pumpM s6)
                    fun (out7, s7) =>
                    withOk "teardown after abort/cancel family succeeds"
                      (teardownM budget s7) fun torn => do
                      let current ← get
                      pure
                        [ checkEq "abort family registers all three commands awaiting"
                            s3.engine.pendingCommands
                            [("2", "abort_and_restore_queue"),
                             ("3", "abort_and_deliver_queue"),
                             ("4", "cancel_subagent")]
                            (fun entries => reprStr entries),
                          checkEq "all three submissions awaiting"
                            s3.submissions
                            [("2", { command := "abort_and_restore_queue", status := .awaiting }),
                             ("3", { command := "abort_and_deliver_queue", status := .awaiting }),
                             ("4", { command := "cancel_subagent", status := .awaiting })]
                            submissionsStr,
                          checkEq "cancel_subagent response completes out of order"
                            out4 (.line [.completed "4" "cancel_subagent" cancelResp] [])
                            pumpStr,
                          checkEq "abort_and_restore_queue response completes its command"
                            out5
                            (.line
                              [.completed "2" "abort_and_restore_queue" restoreResp] [])
                            pumpStr,
                          checkEq "abort_and_deliver_queue response completes its command"
                            out6
                            (.line
                              [.completed "3" "abort_and_deliver_queue" deliverResp] [])
                            pumpStr,
                          checkEq "duplicate restore response surfaces stale"
                            out7
                            (.line
                              [.staleCompletion "2" "abort_and_restore_queue"
                                restoreResp] [])
                            pumpStr,
                          checkBool "each abort/cancel command completed exactly once"
                            (completedCount "2" s7.events == 1
                              && completedCount "3" s7.events == 1
                              && completedCount "4" s7.events == 1)
                            (eventsStr s7.events),
                          checkEq "queued events keep emission order"
                            s7.events
                            [ .completed "1" "negotiate_protocol" negotiateResp,
                              .completed "4" "cancel_subagent" cancelResp,
                              .completed "2" "abort_and_restore_queue" restoreResp,
                              .completed "3" "abort_and_deliver_queue" deliverResp,
                              .staleCompletion "2" "abort_and_restore_queue"
                                restoreResp ]
                            eventsStr,
                          checkBool "abort/cancel family leaves session reusable and unsettled"
                            (!s7.stretchOpen && settledCount s7.events == 0
                              && torn.tornDown)
                            s!"stretchOpen={s7.stretchOpen} tornDown={torn.tornDown} events={eventsStr s7.events}",
                          checkEq "action log" current.log expectedLog actionsStr,
                          checkEq "closeStdin called once"
                            (closeStdinCount current.log) 1 toString,
                          checkEq "terminate called once"
                            (terminateCount current.log) 1 toString ]
  let (assertions, st) ← runScript program script
  report "SS25" st.setupError assertions

private def runSS26 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAck2Bytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck2 ← loadFrame "response_prompt_ack_2.jsonl"
  let abortRespBytes ← readBytes "response_abort_3.jsonl"
  let abortResp ← loadFrame "response_abort_3.jsonl"
  let abortedBytes ← readBytes "prompt_result_aborted_2.jsonl"
  let sessionSettledBytes ← readBytes "session_settled.jsonl"
  let getStateRespBytes ← readBytes "response_get_state_4.jsonl"
  let getStateResp ← loadFrame "response_get_state_4.jsonl"
  let promptP := messageParams "first"
  let promptFrame2 : Frame := .prompt (some "2") promptP
  let abortFrame3 : Frame := .abort (some "3")
  let getStateFrame4 : Frame := .get_state (some "4")
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAck2Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead abortRespBytes)),
      .read (.ok (lineRead abortedBytes)),
      .read (.ok (lineRead sessionSettledBytes)),
      .write (.ok ()),
      .read (.ok (lineRead getStateRespBytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame2),
      .readChunk none,
      .write (writeBytes abortFrame3),
      .readChunk none,
      .readChunk none,
      .readChunk none,
      .write (writeBytes getStateFrame4),
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (out2, s2) =>
          withOk "send abort mid-cycle succeeds"
            (sendM s2 .abort) fun s3 =>
            withOk "pump abort response succeeds" (pumpM s3)
              fun (out4, s4) =>
              withOk "pump unsettled aborted result succeeds"
                (pumpM s4) fun (out5, s5) =>
                withOk "pump session_settled succeeds"
                  (pumpM s5) fun (out6, s6) =>
                  withOk "send get_state after abort settle succeeds"
                    (sendM s6 .get_state) fun s7 =>
                    withOk "pump get_state response succeeds"
                      (pumpM s7) fun (out8, s8) =>
                      withOk "teardown after deferred abort settle succeeds"
                        (teardownM budget s8) fun torn => do
                        let current ← get
                        pure
                          [ checkEq "prompt ack completes the prompt command"
                              out2 (.line [.completed "2" "prompt" promptAck2] [])
                              pumpStr,
                            checkEq "abort response completes abort exactly once"
                              out4 (.line [.completed "3" "abort" abortResp] [])
                              pumpStr,
                            checkBool "abort response leaves the stretch open"
                              (s4.stretchOpen && !s4.engine.settled
                                && s4.stretchOpeners == ["2"])
                              s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled} openers={reprStr s4.stretchOpeners}",
                            checkEq "aborted result with sessionSettled false completes prompt"
                              out5
                              (.line
                                [.promptCompleted "2" (.result true .aborted none)] [])
                              pumpStr,
                            checkBool "deferred settlement keeps the stretch open"
                              (s5.stretchOpen && !s5.engine.settled
                                && s5.stretchOpeners == ["2"])
                              s!"stretchOpen={s5.stretchOpen} settled={s5.engine.settled} openers={reprStr s5.stretchOpeners}",
                            checkEq "session_settled closes the deferred stretch"
                              out6 (.line [.settled] []) pumpStr,
                            checkBool "settlement closes stretch and stores deferred openers cleared"
                              (!s6.stretchOpen && s6.engine.settled
                                && s6.stretchOpeners == [])
                              s!"stretchOpen={s6.stretchOpen} settled={s6.engine.settled} openers={reprStr s6.stretchOpeners}",
                            checkEq "next command completes after abort settle"
                              out8
                              (.line [.completed "4" "get_state" getStateResp] [])
                              pumpStr,
                            checkBool "abort and prompt completion counted once"
                              (completedCount "3" s8.events == 1
                                && promptCompletedCount "2" s8.events == 1
                                && completedCount "4" s8.events == 1
                                && settledCount s8.events == 1)
                              (eventsStr s8.events),
                            checkEq "queued events keep emission order"
                              s8.events
                              [ .completed "1" "negotiate_protocol" negotiateResp,
                                .completed "2" "prompt" promptAck2,
                                .completed "3" "abort" abortResp,
                                .promptCompleted "2" (.result true .aborted none),
                                .settled,
                                .completed "4" "get_state" getStateResp ]
                              eventsStr,
                            checkBool "teardown succeeds after deferred abort settle"
                              (torn.tornDown && !torn.stretchOpen)
                              s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                            checkEq "action log" current.log expectedLog actionsStr,
                            checkEq "closeStdin called once"
                              (closeStdinCount current.log) 1 toString,
                            checkEq "terminate called once"
                              (terminateCount current.log) 1 toString ]
  let (assertions, st) ← runScript program script
  report "SS26" st.setupError assertions

private def runSS27 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAck2Bytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck2 ← loadFrame "response_prompt_ack_2.jsonl"
  let promptResult2Bytes ← readBytes "prompt_result_settled_2.jsonl"
  let sessionSettledBytes ← readBytes "session_settled.jsonl"
  let promptAck3Bytes ← readBytes "response_prompt_ack_3.jsonl"
  let promptAck3 ← loadFrame "response_prompt_ack_3.jsonl"
  let promptResult3Bytes ← readBytes "prompt_result_settled_3.jsonl"
  let promptP1 := messageParams "first"
  let promptP2 := messageParams "second"
  let promptFrame2 : Frame := .prompt (some "2") promptP1
  let promptFrame3 : Frame := .prompt (some "3") promptP2
  let budget := 5000
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAck2Bytes)),
      .read (.ok (lineRead promptResult2Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead sessionSettledBytes)),
      .read (.ok (lineRead promptAck3Bytes)),
      .read (.ok (lineRead promptResult3Bytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1") { protocolVersion := 2 })),
      .readChunk none,
      .write (writeBytes promptFrame2),
      .readChunk none,
      .readChunk none,
      .write (writeBytes promptFrame3),
      .readChunk none,
      .readChunk none,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP1)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (out2, s2) =>
          withOk "pump first settlement succeeds"
            (pumpM s2) fun (out3, s3) =>
            withOk "send second prompt re-arms the stretch"
              (sendM s3 (.prompt promptP2)) fun s4 =>
              withOk "pump deferred twin succeeds"
                (pumpM s4) fun (out5, s5) =>
                withOk "pump second prompt ack succeeds"
                  (pumpM s5) fun (out6, s6) =>
                  withOk "pump second settlement succeeds"
                    (pumpM s6) fun (out7, s7) =>
                    withOk "teardown after final settle succeeds"
                      (teardownM budget s7) fun torn => do
                      let current ← get
                      pure
                        [ checkBool "prompt submission opens the stretch"
                            (s1.stretchOpen && !s1.engine.settled
                              && s1.stretchOpeners == ["2"])
                            s!"stretchOpen={s1.stretchOpen} settled={s1.engine.settled} openers={reprStr s1.stretchOpeners}",
                          checkEq "prompt ack completes the prompt command"
                            out2 (.line [.completed "2" "prompt" promptAck2] [])
                            pumpStr,
                          checkEq "first settlement closes the stretch"
                            out3
                            (.line
                              [.promptCompleted "2" (.result true .completed none),
                               .settled] [])
                            pumpStr,
                          checkBool "first settlement closes stretch and sets engine settled"
                            (!s3.stretchOpen && s3.engine.settled
                              && s3.stretchOpeners == [])
                            s!"stretchOpen={s3.stretchOpen} settled={s3.engine.settled} openers={reprStr s3.stretchOpeners}",
                          checkBool "second prompt re-arms the stretch"
                            (s4.stretchOpen && !s4.engine.settled
                              && s4.stretchOpeners == ["3"])
                            s!"stretchOpen={s4.stretchOpen} settled={s4.engine.settled} openers={reprStr s4.stretchOpeners}",
                          checkEq "re-arm binds the pending-prompt gate operand"
                            s4.engine.pendingPrompts
                            [("2", .completed), ("3", .awaitingResult)] promptTableStr,
                          checkEq "deferred twin pump emits no event"
                            out5 (.line [] []) pumpStr,
                          checkBool "twin leaves the re-armed stretch open and unsettled"
                            (s5.stretchOpen && !s5.engine.settled
                              && s5.stretchOpeners == ["3"])
                            s!"stretchOpen={s5.stretchOpen} settled={s5.engine.settled} openers={reprStr s5.stretchOpeners}",
                          checkEq "twin-stage pending-prompt table binds the awaiting gate"
                            s5.engine.pendingPrompts
                            [("2", .completed), ("3", .awaitingResult)] promptTableStr,
                          checkEq "twin leaves settledCount at one"
                            (settledCount s5.events) 1 toString,
                          checkEq "second prompt ack completes the prompt command"
                            out6 (.line [.completed "3" "prompt" promptAck3] [])
                            pumpStr,
                          checkBool "ack leaves re-armed stretch open and unsettled"
                            (s6.stretchOpen && !s6.engine.settled
                              && s6.stretchOpeners == ["3"]
                              && settledCount s6.events == 1)
                            s!"stretchOpen={s6.stretchOpen} settled={s6.engine.settled} openers={reprStr s6.stretchOpeners} events={eventsStr s6.events}",
                          checkEq "second settlement closes the re-armed stretch"
                            out7
                            (.line
                              [.promptCompleted "3" (.result true .completed none),
                               .settled] [])
                            pumpStr,
                          checkBool "second settlement closes stretch and sets engine settled"
                            (!s7.stretchOpen && s7.engine.settled
                              && s7.stretchOpeners == [])
                            s!"stretchOpen={s7.stretchOpen} settled={s7.engine.settled} openers={reprStr s7.stretchOpeners}",
                          checkBool "each prompt completed once and two settles across the session"
                            (completedCount "2" s7.events == 1
                              && completedCount "3" s7.events == 1
                              && promptCompletedCount "2" s7.events == 1
                              && promptCompletedCount "3" s7.events == 1
                              && settledCount s7.events == 2)
                            (eventsStr s7.events),
                          checkEq "queued events keep emission order"
                            s7.events
                            [ .completed "1" "negotiate_protocol" negotiateResp,
                              .completed "2" "prompt" promptAck2,
                              .promptCompleted "2" (.result true .completed none),
                              .settled,
                              .completed "3" "prompt" promptAck3,
                              .promptCompleted "3" (.result true .completed none),
                              .settled ]
                            eventsStr,
                          checkBool "teardown succeeds after the re-armed stretch settles"
                            (torn.tornDown && !torn.stretchOpen)
                            s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}",
                          checkEq "action log" current.log expectedLog actionsStr,
                          checkEq "closeStdin called once"
                            (closeStdinCount current.log) 1 toString,
                          checkEq "terminate called once"
                            (terminateCount current.log) 1 toString ]
  let (assertions, st) ← runScript program script
  report "SS27" st.setupError assertions

private def runSS28 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let promptP := messageParams "stream"
  let promptFrame : Frame := .prompt (some "2") promptP
  let startMessage : AssistantMessage :=
    { streamMessage "" 0 none with content := [] }
  let partialHel := streamMessage "hel" 0 none
  let partialAll := streamMessage "hello world" 0 none
  let startFrame : Frame :=
    .message_start (.assistant startMessage) (some "msg-1")
  let eventHel : AssistantMessageEvent := .textDelta 0 "hel" partialHel
  let eventLoWorld : AssistantMessageEvent := .textDelta 0 "lo world" partialAll
  let updateHel : Frame :=
    .message_update (.assistant partialHel) eventHel (some "msg-1")
  let updateLoWorld : Frame :=
    .message_update (.assistant partialAll) eventLoWorld (some "msg-1")
  let endMessage := streamMessage "hello world" 0 (some 20.0)
  let endFrame : Frame := .message_end (.assistant endMessage) (some "msg-1")
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .read (.ok (lineRead (lineBytes startFrame))),
      .read (.ok (lineRead (lineBytes updateHel))),
      .read (.ok (lineRead (lineBytes updateLoWorld))),
      .read (.ok (lineRead (lineBytes endFrame))),
      .read (.ok (lineRead promptResultBytes)) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (outAck, s2) =>
          withOk "pump message_start succeeds" (pumpM s2)
            fun (outStart, s3) =>
            withOk "pump first text_delta update succeeds" (pumpM s3)
              fun (outHel, s4) =>
              withOk "pump second text_delta update succeeds" (pumpM s4)
                fun (outLoWorld, s5) =>
                withOk "pump matching message_end succeeds" (pumpM s5)
                  fun (outEnd, s6) =>
                  withOk "pump settled prompt_result succeeds" (pumpM s6)
                    fun (outResult, s7) => do
                    let current ← get
                    pure
                      [ checkEq "prompt ack completes the prompt command"
                          outAck (.line [.completed "2" "prompt" promptAck] [])
                          pumpStr,
                        checkEq "message_start pump stays outcomeless"
                          outStart (.line [] []) pumpStr,
                        checkEq "first text_delta pump emits exact typed delta"
                          outHel
                          (.line [.messageDelta (some "msg-1") eventHel] [])
                          pumpStr,
                        checkEq "second text_delta pump emits exact typed delta"
                          outLoWorld
                          (.line [.messageDelta (some "msg-1") eventLoWorld] [])
                          pumpStr,
                        checkEq "matching message_end emits delivered without mismatch"
                          outEnd
                          (.line
                            [.messageDelivered (some "msg-1") (.assistant endMessage)]
                            [])
                          pumpStr,
                        checkEq "settled prompt_result emits completion then settlement"
                          outResult
                          (.line
                            [.promptCompleted "2" (.result true .completed none),
                             .settled]
                            [])
                          pumpStr,
                        checkEq "queued events keep delta-before-delivered order"
                          s7.events
                          [ .completed "1" "negotiate_protocol" negotiateResp,
                            .completed "2" "prompt" promptAck,
                            .messageDelta (some "msg-1") eventHel,
                            .messageDelta (some "msg-1") eventLoWorld,
                            .messageDelivered (some "msg-1") (.assistant endMessage),
                            .promptCompleted "2" (.result true .completed none),
                            .settled ]
                          eventsStr,
                        checkEq "matching stream emits no messageMismatch"
                          (mismatchCount s7.events) 0 toString,
                        checkEq "queued event count is exact"
                          (s7.events.length) 7 toString,
                        checkEq "action log"
                          current.log
                          [ .spawn,
                            .readChunk none,
                            .write (writeBytes (.negotiate_protocol (some "1")
                              { protocolVersion := 2 })),
                            .readChunk none,
                            .write (writeBytes promptFrame),
                            .readChunk none,
                            .readChunk none,
                            .readChunk none,
                            .readChunk none,
                            .readChunk none,
                            .readChunk none ]
                          actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS28" st.setupError assertions

private def runSS29 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAckBytes ← readBytes "response_prompt_ack_2.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let promptP := messageParams "stream divergent"
  let promptFrame : Frame := .prompt (some "2") promptP
  let startMessage : AssistantMessage :=
    { streamMessage "" 0 none with content := [] }
  let partialHel := streamMessage "hel" 0 none
  let partialAll := streamMessage "hello world" 0 none
  let startFrame : Frame :=
    .message_start (.assistant startMessage) (some "msg-1")
  let eventHel : AssistantMessageEvent := .textDelta 0 "hel" partialHel
  let eventLoWorld : AssistantMessageEvent := .textDelta 0 "lo world" partialAll
  let updateHel : Frame :=
    .message_update (.assistant partialHel) eventHel (some "msg-1")
  let updateLoWorld : Frame :=
    .message_update (.assistant partialAll) eventLoWorld (some "msg-1")
  let divergentEnd := streamMessage "goodbye world" 0 (some 20.0)
  let endFrame : Frame :=
    .message_end (.assistant divergentEnd) (some "msg-1")
  let assembled := streamMessage "hello world" 0 none
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAckBytes)),
      .read (.ok (lineRead (lineBytes startFrame))),
      .read (.ok (lineRead (lineBytes updateHel))),
      .read (.ok (lineRead (lineBytes updateLoWorld))),
      .read (.ok (lineRead (lineBytes endFrame))),
      .read (.ok (lineRead promptResultBytes)) ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds"
        (sendM s0 (.prompt promptP)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1)
          fun (outAck, s2) =>
          withOk "pump message_start succeeds" (pumpM s2)
            fun (outStart, s3) =>
            withOk "pump first text_delta update succeeds" (pumpM s3)
              fun (outHel, s4) =>
              withOk "pump second text_delta update succeeds" (pumpM s4)
                fun (outLoWorld, s5) =>
                withOk "pump divergent message_end succeeds" (pumpM s5)
                  fun (outEnd, s6) =>
                  withOk "pump settled prompt_result succeeds" (pumpM s6)
                    fun (outResult, s7) => do
                    let current ← get
                    pure
                      [ checkEq "prompt ack completes the prompt command"
                          outAck (.line [.completed "2" "prompt" promptAck] [])
                          pumpStr,
                        checkEq "message_start pump stays outcomeless"
                          outStart (.line [] []) pumpStr,
                        checkEq "first text_delta pump emits exact typed delta"
                          outHel
                          (.line [.messageDelta (some "msg-1") eventHel] [])
                          pumpStr,
                        checkEq "second text_delta pump emits exact typed delta"
                          outLoWorld
                          (.line [.messageDelta (some "msg-1") eventLoWorld] [])
                          pumpStr,
                        checkEq "divergent message_end emits delivered then mismatch"
                          outEnd
                          (.line
                            [.messageDelivered (some "msg-1") (.assistant divergentEnd),
                             .messageMismatch (some "msg-1") assembled]
                            [])
                          pumpStr,
                        checkEq "settled prompt_result emits completion then settlement"
                          outResult
                          (.line
                            [.promptCompleted "2" (.result true .completed none),
                             .settled]
                            [])
                          pumpStr,
                        checkEq "queued events keep deltas, delivered, mismatch order"
                          s7.events
                          [ .completed "1" "negotiate_protocol" negotiateResp,
                            .completed "2" "prompt" promptAck,
                            .messageDelta (some "msg-1") eventHel,
                            .messageDelta (some "msg-1") eventLoWorld,
                            .messageDelivered (some "msg-1") (.assistant divergentEnd),
                            .messageMismatch (some "msg-1") assembled,
                            .promptCompleted "2" (.result true .completed none),
                            .settled ]
                          eventsStr,
                        checkEq "divergent stream emits exactly one messageMismatch"
                          (mismatchCount s7.events) 1 toString,
                        checkEq "action log"
                          current.log
                          [ .spawn,
                            .readChunk none,
                            .write (writeBytes (.negotiate_protocol (some "1")
                              { protocolVersion := 2 })),
                            .readChunk none,
                            .write (writeBytes promptFrame),
                            .readChunk none,
                            .readChunk none,
                            .readChunk none,
                            .readChunk none,
                            .readChunk none,
                            .readChunk none ]
                          actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS29" st.setupError assertions

private def runSS30 : IO Nat := do
  let steer1 ← loadFrame "response_steer_1.jsonl"
  let nodata3 ← loadFrame "response_get_state_nodata_1.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let refusalDetail : String :=
    "response data for command 'get_state' does not bind to its declared payload family: " ++
      "expected sessionState, got noData"
  let result : Except String (List Assertion) := do
    let (_, st1) ← submitOk SessionDriverState.new (.steer steerParams)
    let (_, st2) ← submitOk st1 .abort
    let (_, st3) ← submitOk st2 .get_state
    let refusedStep ← stepOk st3 nodata3
    let controlStep ← stepOk refusedStep.state steer1
    pure
      [ checkEq "get_state response without data refuses with exact detail"
          refusedStep.events
          [.completionRefused "3" "get_state" refusalDetail]
          eventsStr,
        checkEq "refused get_state emits no completion"
          (completedCount "3" refusedStep.state.events) 0 toString,
        checkEq "refused get_state submission is finished"
          refusedStep.state.submissions
          [("1", { command := "steer", status := .awaiting }),
           ("2", { command := "abort", status := .awaiting }),
           ("3", { command := "get_state", status := .finished })]
          submissionsStr,
        checkEq "steer ack on declared no-data command still completes"
          controlStep.events [.completed "1" "steer" steer1] eventsStr ]
  match result with
  | .ok assertions => report "SS30" none assertions
  | .error message => report "SS30" (some message) []

private def runSS31 : IO Nat := do
  let steer1 ← loadFrame "response_steer_1.jsonl"
  let setSlow3 ← loadFrame "response_set_slow_mode_mismatch_1.jsonl"
  let unknownRaw4 ← loadFrame "response_unknown_cmd_raw_1.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let enabledDetail : String :=
    "response data for command 'get_state' does not bind to its declared payload family: " ++
      "expected sessionState, got enabled"
  let rawDetail : String :=
    "response data for command 'get_state' does not bind to its declared payload family: " ++
      "expected sessionState, got raw"
  let result : Except String (List Assertion) := do
    let (_, st1) ← submitOk SessionDriverState.new (.steer steerParams)
    let (_, st2) ← submitOk st1 .abort
    let (_, st3) ← submitOk st2 .get_state
    let (_, st4) ← submitOk st3 .get_state
    let variantA ← stepOk st4 setSlow3
    let steerControl ← stepOk variantA.state steer1
    let variantB ← stepOk steerControl.state unknownRaw4
    let uncorrelatedStep ← stepOk SessionDriverState.new unknownRaw4
    pure
      [ checkEq "variant (a) set_slow_mode data under get_state refuses with enabled detail"
          variantA.events
          [.completionRefused "3" "get_state" enabledDetail]
          eventsStr,
        checkEq "variant (a) refusal emits no completion for id 3"
          (completedCount "3" variantA.state.events) 0 toString,
        checkEq "variant (a) refusal marks get_state id 3 finished"
          variantA.state.submissions
          [("1", { command := "steer", status := .awaiting }),
           ("2", { command := "abort", status := .awaiting }),
           ("3", { command := "get_state", status := .finished }),
           ("4", { command := "get_state", status := .awaiting })]
          submissionsStr,
        checkEq "steer ack still completes after refusal"
          steerControl.events [.completed "1" "steer" steer1] eventsStr,
        checkEq "variant (b) raw unknown-command data under get_state refuses with raw detail"
          variantB.events
          [.completionRefused "4" "get_state" rawDetail]
          eventsStr,
        checkEq "variant (b) refusal emits no completion for id 4"
          (completedCount "4" variantB.state.events) 0 toString,
        checkEq "variant (b) refusal marks get_state id 4 finished"
          variantB.state.submissions
          [("1", { command := "steer", status := .finished }),
           ("2", { command := "abort", status := .awaiting }),
           ("3", { command := "get_state", status := .finished }),
           ("4", { command := "get_state", status := .finished })]
          submissionsStr,
        checkEq "unknown-command response with uncorrelated id passes through unchanged"
          uncorrelatedStep.events [.uncorrelatedFrame unknownRaw4] eventsStr,
        checkEq "uncorrelated unknown-command response fabricates no completion"
          (completedCount "4" uncorrelatedStep.state.events) 0 toString ]
  match result with
  | .ok assertions => report "SS31" none assertions
  | .error message => report "SS31" (some message) []

private def runSS32 : IO Nat := do
  let getStateFrame ← loadFrame "response_get_state_2.jsonl"
  let bashFrame ← loadFrame "response_bash_cancelled_2.jsonl"
  let subagentsFrame ← loadFrame "response_get_subagents_1.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let bashParams : BashParams :=
    { command := "sleep 60", excludeFromContext := some true }
  let expectedState : SessionState :=
    { model := none, thinkingLevel := none, configuredThinkingLevel := none,
      thinkingLevels := none, isStreaming := false, isCompacting := false,
      steeringMode := .oneAtATime, followUpMode := .oneAtATime,
      interruptMode := .immediate, continueShortcuts := none, sessionFile := none,
      sessionId := "session-2", sessionName := none,
      autoCompactionEnabled := false, fastModeEnabled := false,
      fastModeActive := false, slowModeSupported := false, slowModeEnabled := false,
      slowModeScope := none, usageLimit := none, tokensPerSecond := none,
      messageCount := 0, queuedMessageCount := 0, hasPendingAsyncWork := false,
      isSettled := false,
      queuedMessages := { steering := [], followUp := [], liveSteered := 0 },
      todoPhases := [], systemPrompt := [], dumpTools := [],
      contextUsage := none, goal := none }
  let expectedBash : BashResult :=
    { backgroundJobs := none, output := "", exitCode := none, cancelled := true,
      timedOut := none, outputIncomplete := none, truncated := false,
      totalLines := 0, totalBytes := 0, outputLines := 0, outputBytes := 0,
      artifactId := none, artifactElidedBytes := none, elidedBytes := none,
      elidedLines := none, columnDroppedBytes := none, columnTruncatedLines := none,
      columnTruncatedRange := none, columnMax := none, artifactError := none,
      minimized := none, workingDir := none, movedCwd := none, errexit := none,
      exited := none, images := none, trace := none, fork := none }
  let expectedSubagents : List SubagentSnapshot :=
    [{ id := "sub-1", index := 0, agent := "scout", agentSource := .bundled,
       description := none, status := .running, task := none, assignment := none,
       sessionFile := none, lastUpdate := 7, progress := none,
       parentToolCallId := none }]
  let renderData : Option ResponseData → String := fun o =>
    match o with
    | some data => encodeFrame (.response none "" true data none none)
    | none => "none"
  let wrongFamilyEvent : SessionEvent :=
    .completed "9" "get_state"
      (.response (some "9") "get_state" true (.enabled true) none none)
  let wrongFrameCommandEvent : SessionEvent :=
    .completed "9" "get_state"
      (.response (some "9") "set_slow_mode" true (.sessionState expectedState) none none)
  let refusedEvent : SessionEvent :=
    .completionRefused "9" "get_state"
      "response data for command 'get_state' does not bind to its declared payload family: expected sessionState, got noData"
  let failedEvent : SessionEvent :=
    .failed "get_state" "9" (some "busy") (some "session_busy")
  let result : Except String (List Assertion) := do
    let (_, st1) ← submitOk SessionDriverState.new (.steer steerParams)
    let (_, st2) ← submitOk st1 .get_state
    let getStateStep ← stepOk st2 getStateFrame
    let getStateEvent :=
      match getStateStep.events with
      | [event] => event
      | _ => .yielded
    let (_, bst1) ← submitOk SessionDriverState.new (.steer steerParams)
    let (_, bst2) ← submitOk bst1 (.bash bashParams)
    let bashStep ← stepOk bst2 bashFrame
    let bashEvent :=
      match bashStep.events with
      | [event] => event
      | _ => .yielded
    let (_, sst1) ← submitOk SessionDriverState.new .get_subagents
    let subagentsStep ← stepOk sst1 subagentsFrame
    let subagentsEvent :=
      match subagentsStep.events with
      | [event] => event
      | _ => .yielded
    pure
      [ checkEq "get_state response emits the completion with its raw frame"
          getStateStep.events [.completed "2" "get_state" getStateFrame] eventsStr,
        checkEq "completedSessionState? returns the exact typed SessionState"
          ((Session.completedSessionState? getStateEvent).map
            (fun state => ResponseData.sessionState state))
          (some (.sessionState expectedState)) renderData,
        checkEq "completedData? returns the exact sessionState payload"
          (Session.completedData? getStateEvent)
          (some (.sessionState expectedState)) renderData,
        checkEq "completedBashResult? none on the get_state event"
          ((Session.completedBashResult? getStateEvent).map
            (fun result => ResponseData.bashResult result))
          none renderData,
        checkEq "completedSubagents? none on the get_state event"
          ((Session.completedSubagents? getStateEvent).map
            (fun subagents => ResponseData.subagents subagents))
          none renderData,
        checkEq "bash response emits the completion with its raw frame"
          bashStep.events [.completed "2" "bash" bashFrame] eventsStr,
        checkEq "completedBashResult? returns the exact typed BashResult"
          ((Session.completedBashResult? bashEvent).map
            (fun result => ResponseData.bashResult result))
          (some (.bashResult expectedBash)) renderData,
        checkEq "get_subagents response emits the completion with its raw frame"
          subagentsStep.events
          [.completed "1" "get_subagents" subagentsFrame] eventsStr,
        checkEq "completedSubagents? returns the exact typed subagent list"
          ((Session.completedSubagents? subagentsEvent).map
            (fun subagents => ResponseData.subagents subagents))
          (some (.subagents expectedSubagents)) renderData,
        checkEq "same-command wrong-family event returns no SessionState"
          ((Session.completedSessionState? wrongFamilyEvent).map
            (fun state => ResponseData.sessionState state))
          none renderData,
        checkEq "same-family wrong-frame-command event returns no SessionState"
          ((Session.completedSessionState? wrongFrameCommandEvent).map
            (fun state => ResponseData.sessionState state))
          none renderData,
        checkEq "completionRefused event yields no completedData?"
          (Session.completedData? refusedEvent) none renderData,
        checkEq "completionRefused event yields no SessionState"
          ((Session.completedSessionState? refusedEvent).map
            (fun state => ResponseData.sessionState state))
          none renderData,
        checkEq "failed event yields no completedData?"
          (Session.completedData? failedEvent) none renderData,
        checkEq "failed event yields no SessionState"
          ((Session.completedSessionState? failedEvent).map
            (fun state => ResponseData.sessionState state))
          none renderData ]
  match result with
  | .ok assertions => report "SS32" none assertions
  | .error message => report "SS32" (some message) []

private def runSS33 : IO Nat := do
  let renderData : Option ResponseData → String := fun o =>
    match o with
    | some data => encodeFrame (.response none "" true data none none)
    | none => "none"
  let newParams : NewSessionParams :=
    { parentSession := none, sessionId := some "sess-1" }
  let switchParams : SwitchSessionParams :=
    { sessionPath := none, sessionId := some "sess-2", provider := none, modelId := none }
  let cancelParams : CancelSubagentParams := { subagentId := "sub-1" }
  let slowParams : SetSlowModeParams := { enabled := true }
  let askParams : SetAskDialogParams := { enabled := false }
  let newPayload : CancellationResult := { cancelled := true }
  let switchPayload : CancellationResult := { cancelled := false }
  let cancelPayload : CancellationResult := { cancelled := true }
  let slowPayload : Bool := true
  let askPayload : Bool := false
  let result : Except String (List Assertion) := do
    let (_, nst) ← submitOk SessionDriverState.new (.new_session newParams)
    let newFrame : Frame :=
      .response (some "1") "new_session" true (.cancellation newPayload) none none
    let newStep ← stepOk nst newFrame
    let newEvent :=
      match newStep.events with
      | [event] => event
      | _ => .yielded
    let (_, wst) ← submitOk SessionDriverState.new (.switch_session switchParams)
    let switchFrame : Frame :=
      .response (some "1") "switch_session" true (.cancellation switchPayload) none none
    let switchStep ← stepOk wst switchFrame
    let switchEvent :=
      match switchStep.events with
      | [event] => event
      | _ => .yielded
    let (_, cst) ← submitOk SessionDriverState.new (.cancel_subagent cancelParams)
    let cancelFrame : Frame :=
      .response (some "1") "cancel_subagent" true (.cancellation cancelPayload) none none
    let cancelStep ← stepOk cst cancelFrame
    let cancelEvent :=
      match cancelStep.events with
      | [event] => event
      | _ => .yielded
    let (_, lst) ← submitOk SessionDriverState.new (.set_slow_mode slowParams)
    let slowFrame : Frame :=
      .response (some "1") "set_slow_mode" true (.enabled slowPayload) none none
    let slowStep ← stepOk lst slowFrame
    let slowEvent :=
      match slowStep.events with
      | [event] => event
      | _ => .yielded
    let (_, ast) ← submitOk SessionDriverState.new (.set_ask_dialog askParams)
    let askFrame : Frame :=
      .response (some "1") "set_ask_dialog" true (.enabled askPayload) none none
    let askStep ← stepOk ast askFrame
    let askEvent :=
      match askStep.events with
      | [event] => event
      | _ => .yielded
    pure
      [ checkEq "new_session response emits the completion"
          newStep.events [.completed "1" "new_session" newFrame] eventsStr,
        checkEq "completedCancellation? returns the exact payload for new_session"
          ((Session.completedCancellation? newEvent).map
            (fun result => ResponseData.cancellation result))
          (some (.cancellation newPayload)) renderData,
        checkEq "switch_session response emits the completion"
          switchStep.events [.completed "1" "switch_session" switchFrame] eventsStr,
        checkEq "completedCancellation? returns the exact payload for switch_session"
          ((Session.completedCancellation? switchEvent).map
            (fun result => ResponseData.cancellation result))
          (some (.cancellation switchPayload)) renderData,
        checkEq "cancel_subagent response emits the completion"
          cancelStep.events [.completed "1" "cancel_subagent" cancelFrame] eventsStr,
        checkEq "completedCancellation? returns the exact payload for cancel_subagent"
          ((Session.completedCancellation? cancelEvent).map
            (fun result => ResponseData.cancellation result))
          (some (.cancellation cancelPayload)) renderData,
        checkEq "set_slow_mode response emits the completion"
          slowStep.events [.completed "1" "set_slow_mode" slowFrame] eventsStr,
        checkEq "completedEnabled? returns the exact flag for set_slow_mode"
          ((Session.completedEnabled? slowEvent).map
            (fun enabled => ResponseData.enabled enabled))
          (some (.enabled slowPayload)) renderData,
        checkEq "set_ask_dialog response emits the completion"
          askStep.events [.completed "1" "set_ask_dialog" askFrame] eventsStr,
        checkEq "completedEnabled? returns the exact flag for set_ask_dialog"
          ((Session.completedEnabled? askEvent).map
            (fun enabled => ResponseData.enabled enabled))
          (some (.enabled askPayload)) renderData,
        checkEq "completedCancellation? none on a set_slow_mode event"
          ((Session.completedCancellation? slowEvent).map
            (fun result => ResponseData.cancellation result))
          none renderData,
        checkEq "completedEnabled? none on a new_session event"
          ((Session.completedEnabled? newEvent).map
            (fun enabled => ResponseData.enabled enabled))
          none renderData ]
  match result with
  | .ok assertions => report "SS33" none assertions
  | .error message => report "SS33" (some message) []

private def runSS34 : IO Nat := do
  let nodataFrame ← loadFrame "response_get_state_nodata_1.jsonl"
  let renderData : Option ResponseData → String := fun o =>
    match o with
    | some data => encodeFrame (.response none "" true data none none)
    | none => "none"
  let modelCost : ModelCost :=
    { input := 1.0, output := 2.0, cacheRead := 0.5, cacheWrite := 0.25 }
  let modelInfo : ModelInfo :=
    { id := "model-1", name := "Model 1", api := "api-1", provider := "provider-1",
      baseUrl := "https://example.invalid", reasoning := true, input := ["text"],
      cost := modelCost, contextWindow := some 1000, maxTokens := some 200,
      headers := none, premiumMultiplier := none, preferWebsockets := none,
      contextPromotionTarget := none, priority := none, thinking := none,
      compat := none }
  let goalValue : Goal :=
    { id := "goal-1", objective := "ship", status := .active, tokenBudget := some 100,
      tokensUsed := 5, timeUsedSeconds := 1.5, createdAt := 10, updatedAt := 11 }
  let restored : RestoredQueuedMessage :=
    { text := "queued steer", richText := none, images := none, audios := none }
  let todoPhases : List TodoPhase :=
    [{ name := "phase-1",
       tasks := [{ content := "task-1", status := .pending, details := some "details",
                   notes := none }] }]
  let message : AgentMessage :=
    .branchSummary { summary := "sum-1", fromId := "from-1", timestamp := 1.0 }
  let expectedRemove : RemoveQueuedMessageResult :=
    { removed := true, images := none, imagesDropped := none }
  let expectedPromote : PromoteQueuedMessageResult := { promoted := true }
  let expectedRestore : AbortAndRestoreQueueResult :=
    { steering := [restored], followUp := [], imagesDropped := none, truncated := none }
  let expectedDeliver : Bool := true
  let expectedDropped : Float := 3.0
  let expectedOpen : OpenSessionResult :=
    { cancelled := false, resumed := true, sessionId := "sess-open", sessionFile := none }
  let expectedFast : FastModeResult := { enabled := true, active := false }
  let expectedCycleLevel : ThinkingLevelCycleResult := { level := .high }
  let expectedLevels : List ThinkingLevel := [.off, .effort .high]
  let expectedCache : CacheWarmingMode := .streaming
  let expectedHeld : List String := ["held-1"]
  let expectedUnknown : List String := ["unknown-1"]
  let expectedGoal : GoalResult := { goal := some goalValue, state := none }
  let expectedFilterEvents : Option (List String) := some ["agent_start"]
  let expectedMessageUpdates : Option MessageUpdates := some .delta
  let expectedHostTools : List String := ["tool-1", "tool-2"]
  let expectedSchemes : List String := ["scheme-1"]
  let expectedSubscription : SubagentSubscriptionLevel := .events
  let expectedModelCycle : ModelCycleResult :=
    { model := modelInfo, thinkingLevel := some (.effort .high), isScoped := false }
  let expectedModels : List ModelInfo := [modelInfo]
  let pickerRow : ModelPickerRow :=
    { provider := "provider-1", id := "m1", name := "M1", role := none, roles := none,
      thinking := none, thinkingLevel := none, overContext := none, current := some true }
  let expectedPicker : ModelPickerResult :=
    { rows := [pickerRow], recent := 1, total := 2 }
  let expectedSlash : List AvailableSlashCommand :=
    [{ name := "/help", aliases := some ["/h"], description := some "help",
       input := some { hint := some "query" }, subcommands := none, source := .builtin }]
  let expectedTokens : TokenUsage :=
    { input := 5, output := 6, reasoning := 0, cacheRead := 1, cacheWrite := 2, total := 14 }
  let expectedStats : SessionStats :=
    { sessionFile := none, sessionId := "session-stats", userMessages := 1,
      assistantMessages := 2, toolCalls := 3, toolResults := 4, totalMessages := 10,
      tokens := expectedTokens, premiumRequests := 0.5, cost := 1.25,
      credits := none, tokensMissingCalls := none, aiu := none, routedModels := none,
      editRejections := none, contextUsage := none }
  let expectedMessages : List AgentMessage := [message]
  let expectedPage : MessagesPage :=
    { messages := [message], totalMessages := 1, nextCursor := none }
  let checkOne (request : SessionRequest) (command : String) (data : ResponseData)
      (check : SessionEvent → List Assertion) : Except String (List Assertion) := do
    let (_, st) ← submitOk SessionDriverState.new request
    let frame : Frame := .response (some "1") command true data none none
    let stepped ← stepOk st frame
    let event :=
      match stepped.events with
      | [event] => event
      | _ => .yielded
    let driverCheck :=
      checkEq s!"{command} response emits its completion"
        stepped.events [.completed "1" command frame] eventsStr
    pure (driverCheck :: check event)
  let result : Except String (List Assertion) := do
    let a1 ← checkOne (.remove_queued_message { message := "rm-1", queue := .steering })
      "remove_queued_message" (.removeQueuedMessage expectedRemove)
      fun event => [
        checkEq "completedRemoveQueuedMessage? returns the exact result"
          ((Session.completedRemoveQueuedMessage? event).map
            (fun result => ResponseData.removeQueuedMessage result))
          (some (.removeQueuedMessage expectedRemove)) renderData ]
    let a2 ← checkOne (.promote_queued_message { message := "promote-1" })
      "promote_queued_message" (.promoteQueuedMessage expectedPromote)
      fun event => [
        checkEq "completedPromoteQueuedMessage? returns the exact result"
          ((Session.completedPromoteQueuedMessage? event).map
            (fun result => ResponseData.promoteQueuedMessage result))
          (some (.promoteQueuedMessage expectedPromote)) renderData ]
    let a3 ← checkOne .abort_and_restore_queue
      "abort_and_restore_queue" (.abortAndRestoreQueue expectedRestore)
      fun event => [
        checkEq "completedAbortAndRestoreQueue? returns the exact result"
          ((Session.completedAbortAndRestoreQueue? event).map
            (fun result => ResponseData.abortAndRestoreQueue result))
          (some (.abortAndRestoreQueue expectedRestore)) renderData ]
    let a4 ← checkOne .abort_and_deliver_queue
      "abort_and_deliver_queue" (.abortAndDeliverQueue expectedDeliver)
      fun event => [
        checkEq "completedAbortAndDeliverQueue? returns the exact flag"
          ((Session.completedAbortAndDeliverQueue? event).map
            (fun aborted => ResponseData.abortAndDeliverQueue aborted))
          (some (.abortAndDeliverQueue expectedDeliver)) renderData ]
    let a5 ← checkOne .clear_context
      "clear_context" (.clearContext expectedDropped)
      fun event => [
        checkEq "completedClearContext? returns the exact dropped count"
          ((Session.completedClearContext? event).map
            (fun dropped => ResponseData.clearContext dropped))
          (some (.clearContext expectedDropped)) renderData ]
    let a6 ← checkOne
      (.open_session { sessionDir := none, sessionId := some "sess-open",
                       provider := none, modelId := none })
      "open_session" (.openSession expectedOpen)
      fun event => [
        checkEq "completedOpenSession? returns the exact result"
          ((Session.completedOpenSession? event).map
            (fun result => ResponseData.openSession result))
          (some (.openSession expectedOpen)) renderData ]
    let a7 ← checkOne (.set_fast_mode { enabled := true })
      "set_fast_mode" (.fastMode expectedFast)
      fun event => [
        checkEq "completedFastMode? returns the exact result"
          ((Session.completedFastMode? event).map
            (fun result => ResponseData.fastMode result))
          (some (.fastMode expectedFast)) renderData ]
    let a8 ← checkOne .cycle_thinking_level
      "cycle_thinking_level" (.thinkingLevelCycle (some expectedCycleLevel))
      fun event => [
        checkEq "completedThinkingLevelCycle? returns the selected level"
          ((Session.completedThinkingLevelCycle? event).map
            (fun result => ResponseData.thinkingLevelCycle result))
          (some (.thinkingLevelCycle (some expectedCycleLevel))) renderData ]
    let a9 ← checkOne .cycle_thinking_level
      "cycle_thinking_level" (.thinkingLevelCycle none)
      fun event => [
        checkEq "completedThinkingLevelCycle? returns some none for null result"
          ((Session.completedThinkingLevelCycle? event).map
            (fun result => ResponseData.thinkingLevelCycle result))
          (some (.thinkingLevelCycle none)) renderData ]
    let a10 ← checkOne .get_available_thinking_levels
      "get_available_thinking_levels" (.availableThinkingLevels expectedLevels)
      fun event => [
        checkEq "completedAvailableThinkingLevels? returns the exact list"
          ((Session.completedAvailableThinkingLevels? event).map
            (fun levels => ResponseData.availableThinkingLevels levels))
          (some (.availableThinkingLevels expectedLevels)) renderData ]
    let a11 ← checkOne (.set_cache_warming { mode := .streaming })
      "set_cache_warming" (.cacheWarmingMode expectedCache)
      fun event => [
        checkEq "completedCacheWarmingMode? returns the exact mode"
          ((Session.completedCacheWarmingMode? event).map
            (fun mode => ResponseData.cacheWarmingMode mode))
          (some (.cacheWarmingMode expectedCache)) renderData ]
    let a12 ← checkOne (.get_session_lease { sessionIds := ["lease-1"] })
      "get_session_lease" (.sessionLease expectedHeld expectedUnknown)
      fun event => [
        checkEq "completedSessionLease? returns the exact held and unknown ids"
          ((Session.completedSessionLease? event).map
            (fun ids => ResponseData.sessionLease ids.1 ids.2))
          (some (.sessionLease expectedHeld expectedUnknown)) renderData ]
    let a13 ← checkOne (.goal { op := .get, objective := none, tokenBudget := none })
      "goal" (.goal expectedGoal)
      fun event => [
        checkEq "completedGoal? returns the exact result"
          ((Session.completedGoal? event).map
            (fun result => ResponseData.goal result))
          (some (.goal expectedGoal)) renderData ]
    let a14 ← checkOne (.set_todos { phases := todoPhases })
      "set_todos" (.todos todoPhases)
      fun event => [
        checkEq "completedTodos? returns the exact phases"
          ((Session.completedTodos? event).map
            (fun phases => ResponseData.todos phases))
          (some (.todos todoPhases)) renderData ]
    let a15 ← checkOne (.set_event_filter { events := some ["agent_start"] })
      "set_event_filter"
      (.eventFilter expectedFilterEvents expectedMessageUpdates)
      fun event => [
        checkEq "completedEventFilter? returns the exact filters"
          ((Session.completedEventFilter? event).map
            (fun filter => ResponseData.eventFilter filter.1 filter.2))
          (some (.eventFilter expectedFilterEvents expectedMessageUpdates)) renderData ]
    let a16 ← checkOne (.set_host_tools { tools := [] })
      "set_host_tools" (.hostTools expectedHostTools)
      fun event => [
        checkEq "completedHostTools? returns the exact tool names"
          ((Session.completedHostTools? event).map
            (fun names => ResponseData.hostTools names))
          (some (.hostTools expectedHostTools)) renderData ]
    let a17 ← checkOne (.set_host_uri_schemes { schemes := [] })
      "set_host_uri_schemes" (.uriSchemes expectedSchemes)
      fun event => [
        checkEq "completedUriSchemes? returns the exact schemes"
          ((Session.completedUriSchemes? event).map
            (fun schemes => ResponseData.uriSchemes schemes))
          (some (.uriSchemes expectedSchemes)) renderData ]
    let a18 ← checkOne (.set_subagent_subscription { level := .progress })
      "set_subagent_subscription" (.subagentSubscription expectedSubscription)
      fun event => [
        checkEq "completedSubagentSubscription? returns the exact level"
          ((Session.completedSubagentSubscription? event).map
            (fun level => ResponseData.subagentSubscription level))
          (some (.subagentSubscription expectedSubscription)) renderData ]
    let a19 ← checkOne
      (.set_model { provider := "provider-1", modelId := "model-1",
                    thinkingLevel := none, role := none })
      "set_model" (.model modelInfo)
      fun event => [
        checkEq "completedModel? returns the exact model"
          ((Session.completedModel? event).map
            (fun model => ResponseData.model model))
          (some (.model modelInfo)) renderData ]
    let a20 ← checkOne .cycle_model
      "cycle_model" (.modelCycle (some expectedModelCycle))
      fun event => [
        checkEq "completedModelCycle? returns the selected model result"
          ((Session.completedModelCycle? event).map
            (fun result => ResponseData.modelCycle result))
          (some (.modelCycle (some expectedModelCycle))) renderData ]
    let a21 ← checkOne .cycle_model
      "cycle_model" (.modelCycle none)
      fun event => [
        checkEq "completedModelCycle? returns some none for null result"
          ((Session.completedModelCycle? event).map
            (fun result => ResponseData.modelCycle result))
          (some (.modelCycle none)) renderData ]
    let a22 ← checkOne .get_available_models
      "get_available_models" (.models expectedModels)
      fun event => [
        checkEq "completedModels? returns the exact model list"
          ((Session.completedModels? event).map
            (fun models => ResponseData.models models))
          (some (.models expectedModels)) renderData ]
    let a23 ← checkOne (.get_model_picker { query := none, limit := none })
      "get_model_picker" (.modelPicker expectedPicker)
      fun event => [
        checkEq "completedModelPicker? returns the exact picker result"
          ((Session.completedModelPicker? event).map
            (fun result => ResponseData.modelPicker result))
          (some (.modelPicker expectedPicker)) renderData ]
    let a24 ← checkOne .get_available_commands
      "get_available_commands" (.slashCommands expectedSlash)
      fun event => [
        checkEq "completedSlashCommands? returns the exact command list"
          ((Session.completedSlashCommands? event).map
            (fun commands => ResponseData.slashCommands commands))
          (some (.slashCommands expectedSlash)) renderData ]
    let a25 ← checkOne .get_session_stats
      "get_session_stats" (.sessionStats expectedStats)
      fun event => [
        checkEq "completedSessionStats? returns the exact stats"
          ((Session.completedSessionStats? event).map
            (fun stats => ResponseData.sessionStats stats))
          (some (.sessionStats expectedStats)) renderData ]
    let a26 ← checkOne .get_messages
      "get_messages" (.getMessages expectedMessages)
      fun event => [
        checkEq "completedMessages? returns the exact message list"
          ((Session.completedMessages? event).map
            (fun messages => ResponseData.getMessages messages))
          (some (.getMessages expectedMessages)) renderData ]
    let a27 ← checkOne (.get_messages_page { cursor := none, limit := some 10 })
      "get_messages_page" (.messagesPage expectedPage)
      fun event => [
        checkEq "completedMessagesPage? returns the exact page"
          ((Session.completedMessagesPage? event).map
            (fun page => ResponseData.messagesPage page))
          (some (.messagesPage expectedPage)) renderData ]
    let (_, rst1) ← submitOk SessionDriverState.new
      (.steer { message := "go", images := none })
    let (_, rst2) ← submitOk rst1 .abort
    let (_, rst3) ← submitOk rst2 .get_state
    let refusedStep ← stepOk rst3 nodataFrame
    let refusedEvent :=
      match refusedStep.events with
      | [event] => event
      | _ => .yielded
    let refusalDetail : String :=
      "response data for command 'get_state' does not bind to its declared payload family: " ++
        "expected sessionState, got noData"
    let failedEvent : SessionEvent :=
      .failed "get_state" "1" (some "busy") (some "session_busy")
    let uncorrelatedFrame : Frame :=
      .response (some "77") "abort" true .noData none none
    let uncorrelatedStep ← stepOk SessionDriverState.new uncorrelatedFrame
    let uncorrelatedEvent :=
      match uncorrelatedStep.events with
      | [event] => event
      | _ => .yielded
    pure
      (a1 ++ a2 ++ a3 ++ a4 ++ a5 ++ a6 ++ a7 ++ a8 ++ a9 ++ a10 ++ a11 ++ a12
        ++ a13 ++ a14 ++ a15 ++ a16 ++ a17 ++ a18 ++ a19 ++ a20 ++ a21 ++ a22
        ++ a23 ++ a24 ++ a25 ++ a26 ++ a27 ++
        [ checkEq "driver-produced refusal emits the typed refusal event"
            refusedStep.events
            [.completionRefused "3" "get_state" refusalDetail] eventsStr,
          checkEq "completionRefused event yields no completedData?"
            (Session.completedData? refusedEvent) none renderData,
          checkEq "completionRefused event yields no SessionState"
            ((Session.completedSessionState? refusedEvent).map
              (fun state => ResponseData.sessionState state))
            none renderData,
          checkEq "failed event yields no completedData?"
            (Session.completedData? failedEvent) none renderData,
          checkEq "uncorrelated response emits an uncorrelatedFrame event"
            uncorrelatedStep.events [.uncorrelatedFrame uncorrelatedFrame] eventsStr,
          checkEq "uncorrelatedFrame event yields no completedData?"
            (Session.completedData? uncorrelatedEvent) none renderData ])
  match result with
  | .ok assertions => report "SS34" none assertions
  | .error message => report "SS34" (some message) []

private def runSS35 : IO Nat := do
  let getStateFrame ← loadFrame "response_get_state_2.jsonl"
  let nodataFrame ← loadFrame "response_get_state_nodata_1.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let refusalDetail : String :=
    "response data for command 'get_state' does not bind to its declared payload family: " ++
      "expected sessionState, got noData"
  let renderAck : Option Unit → String := fun o =>
    match o with
    | some _ => "some ()"
    | none => "none"
  let checkOne (request : SessionRequest) (command : String) :
      Except String (List Assertion) := do
    let (_, st) ← submitOk SessionDriverState.new request
    let frame : Frame := .response (some "1") command true .noData none none
    let stepped ← stepOk st frame
    let event :=
      match stepped.events with
      | [event] => event
      | _ => .yielded
    pure
      [ checkEq s!"{command} response emits its completion"
          stepped.events [.completed "1" command frame] eventsStr,
        checkEq s!"completedAck? == some () for {command}"
          (Session.completedAck? event) (some ()) renderAck ]
  let steerRawFrame : Frame :=
    .response (some "9") "steer" true (.raw (Lean.Json.mkObj [])) none none
  let steerRawEvent : SessionEvent := .completed "9" "steer" steerRawFrame
  let failedEvent : SessionEvent :=
    .failed "steer" "9" (some "busy") (some "session_busy")
  let slowFrame : Frame := .response (some "1") "set_slow_mode" true (.enabled true) none none
  let result : Except String (List Assertion) := do
    let a1 ← checkOne (.steer steerParams) "steer"
    let a2 ← checkOne (.follow_up { message := "go", images := none }) "follow_up"
    let a3 ← checkOne .abort "abort"
    let a4 ← checkOne .resume "resume"
    let a5 ← checkOne .abort_bash "abort_bash"
    let a6 ← checkOne (.set_steering_mode { mode := .oneAtATime }) "set_steering_mode"
    let a7 ← checkOne (.set_follow_up_mode { mode := .oneAtATime }) "set_follow_up_mode"
    let a8 ← checkOne (.set_interrupt_mode { mode := .immediate }) "set_interrupt_mode"
    let a9 ← checkOne (.set_auto_compaction { enabled := true }) "set_auto_compaction"
    let a10 ← checkOne (.set_auto_retry { enabled := true }) "set_auto_retry"
    let a11 ← checkOne .abort_retry "abort_retry"
    let a12 ← checkOne (.set_thinking_level { level := .off }) "set_thinking_level"
    let a13 ← checkOne (.set_session_name { name := "session-name" }) "set_session_name"
    let a14 ← checkOne (.steer_subagent { subagentId := "sub-1", message := "go" })
      "steer_subagent"
    let a15 ← checkOne (.set_label { entryId := "e1", label := some "bug" }) "set_label"
    let (_, gst1) ← submitOk SessionDriverState.new (.steer steerParams)
    let (_, gst2) ← submitOk gst1 .get_state
    let getStateStep ← stepOk gst2 getStateFrame
    let getStateEvent :=
      match getStateStep.events with
      | [event] => event
      | _ => .yielded
    let (_, rst1) ← submitOk SessionDriverState.new (.steer steerParams)
    let (_, rst2) ← submitOk rst1 .abort
    let (_, rst3) ← submitOk rst2 .get_state
    let refusedStep ← stepOk rst3 nodataFrame
    let refusedEvent :=
      match refusedStep.events with
      | [event] => event
      | _ => .yielded
    let (_, sst) ← submitOk SessionDriverState.new (.set_slow_mode { enabled := true })
    let slowStep ← stepOk sst slowFrame
    let slowEvent :=
      match slowStep.events with
      | [event] => event
      | _ => .yielded
    pure
      (a1 ++ a2 ++ a3 ++ a4 ++ a5 ++ a6 ++ a7 ++ a8 ++ a9 ++ a10 ++ a11 ++ a12
        ++ a13 ++ a14 ++ a15 ++
        [ checkEq "get_state completion emits no ack"
            getStateStep.events [.completed "2" "get_state" getStateFrame] eventsStr,
          checkEq "completedAck? none on a driver-produced get_state completion"
            (Session.completedAck? getStateEvent) none renderAck,
          checkEq "completedAck? none on a constructed steer event carrying raw data"
            (Session.completedAck? steerRawEvent) none renderAck,
          checkEq "driver-produced refusal emits the typed refusal event"
            refusedStep.events
            [.completionRefused "3" "get_state" refusalDetail] eventsStr,
          checkEq "completedAck? none on a completionRefused event"
            (Session.completedAck? refusedEvent) none renderAck,
          checkEq "completedAck? none on a failed event"
            (Session.completedAck? failedEvent) none renderAck,
          checkEq "set_slow_mode completion emits its raw frame"
            slowStep.events [.completed "1" "set_slow_mode" slowFrame] eventsStr,
          checkEq "completedAck? none on a set_slow_mode completion"
            (Session.completedAck? slowEvent) none renderAck ])
  match result with
  | .ok assertions => report "SS35" none assertions
  | .error message => report "SS35" (some message) []

private def rawTypeMember? (raw : Lean.Json) : Option Lean.Json :=
  match raw with
  | .obj o => o.get? "type"
  | _ => none

private def renderJsonOpt : Option Lean.Json → String
  | some j => Lean.Json.compress j
  | none => "none"

private def runTier3Kind (id fixture wireName : String) (kind : Tier3EventKind) :
    IO Nat := do
  let frame ← loadFrame fixture
  let result : Except String (List Assertion) := do
    let raw ←
      match frame with
      | .unknown_frame raw => pure raw
      | other =>
          throw s!"fixture {fixture} decoded to {encodeFrame other}, not unknown_frame"
    let step ← stepOk SessionDriverState.new frame
    let expected : List SessionEvent := [.tier3Event kind raw]
    pure
      [ checkEq s!"{id} fixture unknown_frame type member equals {wireName}"
          (rawTypeMember? raw) (some (.str wireName)) renderJsonOpt,
        checkEq s!"{id} step emits exactly one tier3Event with the decoded raw payload"
          step.events expected eventsStr,
        checkEq s!"{id} next state event queue equals the same single event"
          step.state.events expected eventsStr,
        checkEq s!"{id} step emits no replies"
          step.replies ([] : List Frame) (fun r => reprStr (r.map encodeFrame)) ]
  match result with
  | .ok assertions => report id none assertions
  | .error message => report id (some message) []

private def runSS43 : IO Nat := do
  let fixtureFrame ← loadFrame "event_unknown_kind.jsonl"
  let nonObject : Frame := Frame.unknown_frame (.str "hello")
  let result : Except String (List Assertion) := do
    let raw ←
      match fixtureFrame with
      | .unknown_frame raw => pure raw
      | other =>
          throw s!"fixture event_unknown_kind.jsonl decoded to {encodeFrame other}, not unknown_frame"
    let step ← stepOk SessionDriverState.new fixtureFrame
    let nonObjectStep ← stepOk SessionDriverState.new nonObject
    pure
      [ checkEq "SS43 fixture unknown_frame type member equals quantum_sync"
          (rawTypeMember? raw) (some (.str "quantum_sync")) renderJsonOpt,
        checkEq "SS43 unknown kind emits no event"
          step.events ([] : List SessionEvent) eventsStr,
        checkEq "SS43 unknown kind emits no replies"
          step.replies ([] : List Frame) (fun r => reprStr (r.map encodeFrame)),
        checkBool "SS43 unknown kind leaves the state event queue empty"
          step.state.events.isEmpty s!"events={eventsStr step.state.events}",
        checkEq "SS43 non-object unknown frame emits no event"
          nonObjectStep.events ([] : List SessionEvent) eventsStr,
        checkEq "SS43 non-object unknown frame emits no replies"
          nonObjectStep.replies ([] : List Frame) (fun r => reprStr (r.map encodeFrame)),
        checkBool "SS43 non-object unknown frame leaves the state event queue empty"
          nonObjectStep.state.events.isEmpty
          s!"events={eventsStr nonObjectStep.state.events}" ]
  match result with
  | .ok assertions => report "SS43" none assertions
  | .error message => report "SS43" (some message) []

private def runSS36 : IO Nat :=
  runTier3Kind "SS36" "event_model_changed.jsonl" "model_changed" .modelChanged

private def runSS37 : IO Nat :=
  runTier3Kind "SS37" "event_thinking_level_changed.jsonl" "thinking_level_changed"
    .thinkingLevelChanged

private def runSS38 : IO Nat :=
  runTier3Kind "SS38" "event_retry_fallback_applied.jsonl" "retry_fallback_applied"
    .retryFallbackApplied

private def runSS39 : IO Nat :=
  runTier3Kind "SS39" "event_retry_fallback_succeeded.jsonl" "retry_fallback_succeeded"
    .retryFallbackSucceeded

private def runSS40 : IO Nat :=
  runTier3Kind "SS40" "event_auto_retry_start.jsonl" "auto_retry_start"
    .autoRetryStart

private def runSS41 : IO Nat :=
  runTier3Kind "SS41" "event_auto_retry_end.jsonl" "auto_retry_end" .autoRetryEnd

private def runSS42 : IO Nat :=
  runTier3Kind "SS42" "event_extension_ui_request.jsonl" "extension_ui_request"
    .extensionUiRequest

private def runSS44 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiate1Bytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiate3Bytes ← readBytes "response_negotiate_protocol_3.jsonl"
  let open4Bytes ← readBytes "response_open_session_4.jsonl"
  let steer2Bytes ← readBytes "response_steer_2.jsonl"
  let steer2 ← loadFrame "response_steer_2.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let requestedSessionId : String := "sess-1"
  let steerFrame : Frame := .steer (some "2") steerParams
  let negotiate1Frame : Frame :=
    .negotiate_protocol (some "1") { protocolVersion := 2 }
  let negotiate3Frame : Frame :=
    .negotiate_protocol (some "3") { protocolVersion := 2 }
  let bindFrame : Frame :=
    .open_session (some "4")
      { sessionDir := none, sessionId := some requestedSessionId,
        provider := none, modelId := none }
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiate1Bytes)),
      .write (.ok ()),
      .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .write (.ok ()),
      .read (.ok (lineRead negotiate3Bytes)),
      .read (.ok (lineRead open4Bytes)),
      .read (.ok (lineRead steer2Bytes)) ]
  let expectedFullLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes negotiate1Frame),
      .readChunk none,
      .write (writeBytes steerFrame),
      .spawn,
      .readChunk none,
      .write (writeBytes negotiate3Frame),
      .write (writeBytes bindFrame),
      .readChunk none,
      .readChunk none,
      .readChunk none ]
  let expectedAttachStage : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes negotiate3Frame),
      .write (writeBytes bindFrame),
      .readChunk none,
      .readChunk none ]
  let optionStatusStr : Option SubmissionState → String
    | some status => statusStr status
    | none => "none"
  let isWrite : ScriptAction → Bool
    | .write _ => true
    | _ => false
  let writesOf (actions : List ScriptAction) : List ScriptAction :=
    actions.filter isWrite
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send steer succeeds" (sendM s0 (.steer steerParams)) fun s1 =>
        withOk "attach succeeds" (attachM requestedSessionId s1) fun sAttached =>
          withOk "pump steer response succeeds" (pumpM sAttached)
            fun (pumpOut, sFinal) => do
              let current ← get
              let attachStage := (current.log.drop 5).take 6
              let openSessionId? : Option String :=
                match sAttached.events.filter (fun event =>
                    match event with
                    | .completed id _ _ => id == "4"
                    | _ => false) with
                | [event] =>
                    (Session.completedOpenSession? event).map
                      (fun result => result.sessionId)
                | _ => none
              let steerStatus? : Option SubmissionState :=
                match sFinal.submissions.filter (fun entry => entry.1 == "2") with
                | [(_, record)] => some record.status
                | _ => none
              pure
                [ checkEq "rehydration leaves steer awaiting under id 2"
                    s1.submissions
                    [("2", { command := "steer", status := .awaiting })]
                    submissionsStr,
                  checkEq "rehydration advances nextId to 3"
                    s1.engine.nextId 3 toString,
                  checkEq "attach returns the preserved registry"
                    sAttached.submissions
                    [("2", { command := "steer", status := .awaiting }),
                     ("4", { command := "open_session", status := .finished })]
                    submissionsStr,
                  checkEq "attach preserves pendingCommands with only steer left"
                    sAttached.engine.pendingCommands [("2", "steer")]
                    (fun entries => reprStr entries),
                  checkEq "attach leaves no pending prompts"
                    sAttached.engine.pendingPrompts
                    ([] : List (String × PromptProgress)) promptTableStr,
                  checkBool "attach leaves the settlement stretch closed"
                    (!sAttached.stretchOpen)
                    s!"stretchOpen={sAttached.stretchOpen}",
                  checkBool "attach renegotiates the engine"
                    sAttached.engine.negotiated
                    s!"negotiated={sAttached.engine.negotiated}",
                  checkEq "attach advances nextId to 5"
                    sAttached.engine.nextId 5 toString,
                  checkEq "attach records no parse errors"
                    sAttached.parseErrors ([] : List WireError)
                    (fun errs => reprStr errs),
                  checkEq "bind completion decodes the requested session id"
                    openSessionId? (some requestedSessionId) (fun o => reprStr o),
                  checkEq "pump emits only the steer completion with no replies"
                    pumpOut
                    (.line [.completed "2" "steer" steer2] []) pumpStr,
                  checkEq "negotiate completion counted once"
                    (completedCount "3" sFinal.events) 1 toString,
                  checkEq "bind completion counted once"
                    (completedCount "4" sFinal.events) 1 toString,
                  checkEq "steer completion counted once"
                    (completedCount "2" sFinal.events) 1 toString,
                  checkEq "steer registry entry finishes after pump"
                    steerStatus? (some .finished) optionStatusStr,
                  checkEq "full action log"
                    current.log expectedFullLog actionsStr,
                  checkEq "attach-stage action log"
                    attachStage expectedAttachStage actionsStr,
                  checkEq "attach writes exactly the negotiate reply and bind frame"
                    (writesOf attachStage)
                    [.write (writeBytes negotiate3Frame),
                     .write (writeBytes bindFrame)]
                    actionsStr,
                  checkBool "attach writes never carry the in-flight steer frame"
                    ((writesOf attachStage).filter
                      (fun action => action == .write (writeBytes steerFrame))).isEmpty
                    (actionsStr attachStage) ]
  let (assertions, st) ← runScript program script
  report "SS44" st.setupError assertions

private def runSS45 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiate1Bytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiate3Bytes ← readBytes "response_negotiate_protocol_3.jsonl"
  let openOtherBytes ← readBytes "response_open_session_4_other.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let requestedSessionId : String := "sess-1"
  let steerFrame : Frame := .steer (some "2") steerParams
  let negotiate1Frame : Frame :=
    .negotiate_protocol (some "1") { protocolVersion := 2 }
  let negotiate3Frame : Frame :=
    .negotiate_protocol (some "3") { protocolVersion := 2 }
  let bindFrame : Frame :=
    .open_session (some "4")
      { sessionDir := none, sessionId := some requestedSessionId,
        provider := none, modelId := none }
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiate1Bytes)),
      .write (.ok ()),
      .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .write (.ok ()),
      .read (.ok (lineRead negotiate3Bytes)),
      .read (.ok (lineRead openOtherBytes)) ]
  let expectedFullLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes negotiate1Frame),
      .readChunk none,
      .write (writeBytes steerFrame),
      .spawn,
      .readChunk none,
      .write (writeBytes negotiate3Frame),
      .write (writeBytes bindFrame),
      .readChunk none,
      .readChunk none ]
  let expectedAttachStage : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes negotiate3Frame),
      .write (writeBytes bindFrame),
      .readChunk none,
      .readChunk none ]
  let isWrite : ScriptAction → Bool
    | .write _ => true
    | _ => false
  let writesOf (actions : List ScriptAction) : List ScriptAction :=
    actions.filter isWrite
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send steer succeeds" (sendM s0 (.steer steerParams)) fun s1 => do
        match ← attachM requestedSessionId s1 with
        | .ok state =>
            pure [checkBool "attach onto a child reporting another session id must refuse"
              false (sessionResultStr (.ok state))]
        | .error err => do
            let current ← get
            let attachStage := (current.log.drop 5).take 6
            pure
              [ checkEq "attach refuses typed naming the requested session id"
                  err (.attachSessionUnknown requestedSessionId)
                  (fun e => reprStr e),
                checkEq "rehydration leaves steer awaiting under id 2"
                  s1.submissions
                  [("2", { command := "steer", status := .awaiting })]
                  submissionsStr,
                checkEq "rehydration advances nextId to 3"
                  s1.engine.nextId 3 toString,
                checkEq "full action log"
                  current.log expectedFullLog actionsStr,
                checkEq "attach-stage action log"
                  attachStage expectedAttachStage actionsStr,
                checkEq "attach writes exactly the negotiate reply and bind frame"
                  (writesOf attachStage)
                  [.write (writeBytes negotiate3Frame),
                   .write (writeBytes bindFrame)]
                  actionsStr,
                checkEq "closeStdin not called after refusal"
                  (closeStdinCount current.log) 0 toString,
                checkEq "terminate not called after refusal"
                  (terminateCount current.log) 0 toString ]
  let (assertions, st) ← runScript program script
  report "SS45" st.setupError assertions

private def runSS46 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiate1Bytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let promptAck2Bytes ← readBytes "response_prompt_ack_2.jsonl"
  let negotiate3Bytes ← readBytes "response_negotiate_protocol_3.jsonl"
  let open4Bytes ← readBytes "response_open_session_4.jsonl"
  let promptResultBytes ← readBytes "prompt_result_settled_2.jsonl"
  let negotiate1Resp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAck2 ← loadFrame "response_prompt_ack_2.jsonl"
  let negotiate3Resp ← loadFrame "response_negotiate_protocol_3.jsonl"
  let open4Resp ← loadFrame "response_open_session_4.jsonl"
  let promptParams : PromptParams :=
    { message := "work", images := none, streamingBehavior := none }
  let requestedSessionId : String := "sess-1"
  let budget := 5000
  let promptFrame : Frame := .prompt (some "2") promptParams
  let negotiate1Frame : Frame :=
    .negotiate_protocol (some "1") { protocolVersion := 2 }
  let negotiate3Frame : Frame :=
    .negotiate_protocol (some "3") { protocolVersion := 2 }
  let bindFrame : Frame :=
    .open_session (some "4")
      { sessionDir := none, sessionId := some requestedSessionId,
        provider := none, modelId := none }
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiate1Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead promptAck2Bytes)),
      .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .write (.ok ()),
      .read (.ok (lineRead negotiate3Bytes)),
      .read (.ok (lineRead open4Bytes)),
      .read (.ok (lineRead promptResultBytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let expectedFullLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes negotiate1Frame),
      .readChunk none,
      .write (writeBytes promptFrame),
      .readChunk none,
      .spawn,
      .readChunk none,
      .write (writeBytes negotiate3Frame),
      .write (writeBytes bindFrame),
      .readChunk none,
      .readChunk none,
      .readChunk none,
      .closeStdin,
      .readChunk (some budget),
      .terminate ]
  let expectedAttachedEvents : List SessionEvent :=
    [ .completed "1" "negotiate_protocol" negotiate1Resp,
      .completed "2" "prompt" promptAck2,
      .completed "3" "negotiate_protocol" negotiate3Resp,
      .completed "4" "open_session" open4Resp ]
  let expectedAttachedSubmissions : List (String × SubmissionRecord) :=
    [("2", { command := "prompt", status := .finished }),
     ("4", { command := "open_session", status := .finished })]
  let observedStretchChecks (stage : String) (state : SessionDriverState) :
      List Assertion :=
    [ checkBool s!"{stage}: stretch open" state.stretchOpen
        s!"stretchOpen={state.stretchOpen}",
      checkEq s!"{stage}: stretch openers" state.stretchOpeners ["2"]
        (fun l => reprStr l),
      checkBool s!"{stage}: engine settlement observation re-armed false"
        (!state.engine.settled) s!"settled={state.engine.settled}",
      checkEq s!"{stage}: pending prompts" state.engine.pendingPrompts
        [("2", .awaitingResult)] promptTableStr ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds" (sendM s0 (.prompt promptParams)) fun s1 =>
        withOk "pump prompt ack succeeds" (pumpM s1) fun (_, s2) =>
          withOk "attach succeeds" (attachM requestedSessionId s2)
            fun sAttached => do
            let preRefusal ← get
            let refusalAssertions ←
              match ← teardownM budget sAttached with
              | .ok _ =>
                  pure [checkBool "teardown with open stretch must refuse"
                    false "got ok state"]
              | .error err => do
                  let afterRefusal ← get
                  let refusedTyped :=
                    match err with
                    | .teardownWithOpenStretch => true
                    | _ => false
                  pure
                    [ checkBool "teardown with open stretch refuses typed"
                        refusedTyped (sessionResultStr (.error err)),
                      checkEq "refusal performs no hook calls"
                        afterRefusal.log preRefusal.log actionsStr,
                      checkEq "closeStdin not called during refusal"
                        (closeStdinCount afterRefusal.log) 0 toString,
                      checkEq "terminate not called during refusal"
                        (terminateCount afterRefusal.log) 0 toString ]
            withOk "pump prompt settlement succeeds" (pumpM sAttached)
              fun (pumpOut, sSettled) => do
              let attachStateChecks : List Assertion :=
                observedStretchChecks "rehydrated" s2 ++
                observedStretchChecks "attached" sAttached ++
                refusalAssertions ++
                [ checkEq "attach preserves the inherited events"
                    sAttached.events expectedAttachedEvents eventsStr,
                  checkEq "attach preserves the inherited registry"
                    sAttached.submissions expectedAttachedSubmissions
                    submissionsStr,
                  checkEq "attach leaves no pending commands"
                    sAttached.engine.pendingCommands
                    ([] : List (String × String)) (fun e => reprStr e),
                  checkBool "mid-stretch refusal leaves tornDown false"
                    (!sAttached.tornDown)
                    s!"tornDown={sAttached.tornDown}" ]
              let settleChecks : List Assertion :=
                [ checkEq "settle pump emits only promptCompleted then settled"
                    pumpOut
                    (.line [.promptCompleted "2" (.result true .completed none),
                            .settled] [])
                    pumpStr,
                  checkEq "settled event counted once"
                    (settledCount sSettled.events) 1 toString,
                  checkEq "prompt completion for id 2 counted once"
                    (promptCompletedCount "2" sSettled.events) 1 toString,
                  checkBool "settle closes the stretch"
                    (!sSettled.stretchOpen)
                    s!"stretchOpen={sSettled.stretchOpen}",
                  checkEq "settle clears the stretch openers"
                    sSettled.stretchOpeners ([] : List String)
                    (fun l => reprStr l),
                  checkBool "settle sets the engine settled flag"
                    sSettled.engine.settled
                    s!"settled={sSettled.engine.settled}" ]
              let preTeardown ← get
              match ← teardownM budget sSettled with
              | .error terr =>
                  pure <|
                    attachStateChecks ++ settleChecks ++
                    [ checkBool "teardown after settle must succeed" false
                        (sessionResultStr (.error terr)) ]
              | .ok torn => do
                  let afterTeardown ← get
                  let teardownStage :=
                    afterTeardown.log.drop preTeardown.log.length
                  let teardownChecks : List Assertion :=
                    [ checkEq "teardown action log closes stdin, drains armed, terminates"
                        teardownStage
                        [.closeStdin, .readChunk (some budget), .terminate]
                        actionsStr,
                      checkEq "full action log"
                        afterTeardown.log expectedFullLog actionsStr,
                      checkEq "closeStdin called once"
                        (closeStdinCount afterTeardown.log) 1 toString,
                      checkEq "terminate called exactly once"
                        (terminateCount afterTeardown.log) 1 toString,
                      checkBool "teardown returns torn down state"
                        (torn.tornDown && !torn.stretchOpen)
                        s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}" ]
                  match ← sendM torn .abort with
                  | .ok state =>
                      pure <|
                        attachStateChecks ++ settleChecks ++ teardownChecks ++
                        [ checkBool "send after teardown must refuse" false
                            (sessionResultStr (.ok state)) ]
                  | .error sendErr => do
                      let afterSend ← get
                      let sendRefused :=
                        match sendErr with
                        | .submissionAfterTeardown => true
                        | _ => false
                      pure <|
                        attachStateChecks ++ settleChecks ++ teardownChecks ++
                        [ checkBool "send after teardown refuses typed"
                            sendRefused (sessionResultStr (.error sendErr)),
                          checkEq "action log unchanged by post-teardown refusal"
                            afterSend.log afterTeardown.log actionsStr ]
  let (assertions, st) ← runScript program script
  report "SS46" st.setupError assertions

private def accumulatorEntriesStr
    (entries : List (Option String × AssistantMessage)) : String :=
  entries.foldl (fun acc (messageId, message) =>
    acc ++ s!"({reprStr messageId},{encodeFrame (.message_end (.assistant message) none)}); ")
    "(empty)"

private def assembledMessageStr : Option AssistantMessage → String
  | some message => encodeFrame (.message_end (.assistant message) none)
  | none => "none"

private def runSS47 : IO Nat := do
  let readyFrame ← loadFrame "ready_v2_capability.jsonl"
  let promptParams : PromptParams :=
    { message := "work", images := none, streamingBehavior := none }
  let startMessage : AssistantMessage :=
    { streamMessage "" 0 none with content := [] }
  let partialStart := streamMessage "" 0 none
  let partialHel := streamMessage "hel" 0 none
  let buildState (contentIndex : Int) : Except String SessionDriverState := do
    let readyStep ← stepOk SessionDriverState.new readyFrame
    let (_, stSubmitted) ← submitOk readyStep.state (.prompt promptParams)
    let startStep ← stepOk stSubmitted
      (.message_start (.assistant startMessage) (some "msg-1"))
    let textStartStep ← stepOk startStep.state
      (.message_update (.assistant partialStart)
        (.textStart contentIndex partialStart) (some "msg-1"))
    let deltaStep ← stepOk textStartStep.state
      (.message_update (.assistant partialHel)
        (.textDelta contentIndex "hel" partialHel) (some "msg-1"))
    pure deltaStep.state
  let mentionsContext (message : String) : Bool :=
    (message.splitOn "session snapshot").length > 1
  let refusalAssertion (label : String) (json : Lean.Json) : Assertion :=
    match Session.restore json with
    | .error err =>
        checkBool label (mentionsContext err) s!"error={reprStr err}"
    | .ok state =>
        checkBool label false s!"restored a state instead of refusing: {stateBrief state}"
  let userMessage : UserMessage :=
    { content := .blocks []
      parentIrc := none
      synthetic := none
      steering := none
      liveSteered := none
      historyRewriteAt := none
      attribution := none
      providerPayload := none
      timestamp := 0.0 }
  match buildState 0 with
  | .error message => report "SS47" (some message) []
  | .ok st =>
      let originalSnapshot := Session.snapshot st
      let projected : SessionDriverState := { st with events := [], parseErrors := [] }
      let snapshotEntries :=
        AssistantMessageAccumulator.snapshot st.engine.messageAssembly
      let originalAssemble :=
        AssistantMessageAccumulator.assemble? st.engine.messageAssembly (some "msg-1")
      let sourceHasDelta :=
        st.events.any fun event =>
          match event with
          | .messageDelta (some "msg-1") _ => true
          | _ => false
      let honestAssertions : List Assertion :=
        match Session.restore originalSnapshot with
        | .error err =>
            [ checkBool "honest snapshot restores to ok" false s!"error={reprStr err}" ]
        | .ok restored =>
            let restoredEntries :=
              AssistantMessageAccumulator.snapshot restored.engine.messageAssembly
            let restoredAssemble :=
              AssistantMessageAccumulator.assemble? restored.engine.messageAssembly
                (some "msg-1")
            let entryAssertions : List Assertion :=
              match originalAssemble, restoredAssemble with
              | some m0, some m1 =>
                  [ checkEq "original snapshot gives the msg-1 entry with assemble? message"
                      snapshotEntries [(some "msg-1", m0)] accumulatorEntriesStr,
                    checkEq "restored snapshot gives the msg-1 entry with restore assemble? message"
                      restoredEntries [(some "msg-1", m1)] accumulatorEntriesStr,
                    checkEq "restored snapshot entry list equals original snapshot entry list"
                      restoredEntries snapshotEntries accumulatorEntriesStr,
                    checkBool "restored assemble? equals original assemble?"
                      (m1 == m0)
                      s!"restored={assembledMessageStr (some m1)} original={assembledMessageStr (some m0)}" ]
              | _, _ =>
                  [ checkBool "original and restored assemble? both return msg-1" false
                      s!"original={assembledMessageStr originalAssemble} restored={assembledMessageStr restoredAssemble}" ]
            entryAssertions ++
              [ checkEq "restore full-state BEq round-trip" restored projected stateBrief,
                checkBool "source event queue is non-empty" (!st.events.isEmpty)
                  (eventsStr st.events),
                checkBool "source queue carries the message_update delta" sourceHasDelta
                  (eventsStr st.events),
                checkEq "restored event queue is empty" restored.events
                  ([] : List SessionEvent) eventsStr,
                checkEq "restored parse errors are empty" restored.parseErrors
                  ([] : List WireError) (fun e => reprStr e),
                checkEq "projected event queue is empty" projected.events
                  ([] : List SessionEvent) eventsStr,
                checkEq "projected parse errors are empty" projected.parseErrors
                  ([] : List WireError) (fun e => reprStr e) ]
      let framedState : SessionDriverState :=
        { st with
          framing :=
            { ready := [String.toUTF8 "head", String.toUTF8 "line"]
              chunks := [String.toUTF8 "tail", String.toUTF8 "par"]
              buffered := 7 } }
      let framedProjected : SessionDriverState :=
        { framedState with events := [], parseErrors := [] }
      let framingAssertions : List Assertion :=
        match Session.restore (Session.snapshot framedState) with
        | .error err =>
            [ checkBool "framing snapshot restores to ok" false
                s!"error={reprStr err}" ]
        | .ok restoredFramed =>
            [ checkBool "framing snapshot preserves ready lines and partial chunks"
                (restoredFramed.framing == framedState.framing)
                s!"restored={reprStr restoredFramed.framing.buffered}/{restoredFramed.framing.ready.length}/{restoredFramed.framing.chunks.length} expected={framedState.framing.buffered}/{framedState.framing.ready.length}/{framedState.framing.chunks.length}",
              checkEq "framing snapshot full-state BEq round-trip" restoredFramed
                framedProjected stateBrief ]
      let missingNextId : Lean.Json :=
        match originalSnapshot with
        | .obj o =>
            Lean.Json.mkObj (o.toList.filter fun (key, _) => key != "nextId")
        | other => other
      let nonAssistantSnapshot : Lean.Json :=
        match originalSnapshot with
        | .obj o =>
            Lean.Json.mkObj <|
              o.toList.map fun (key, value) =>
                if key == "messageAssemblies" then
                  match value with
                  | .arr entries =>
                      let updated := entries.map fun entry =>
                        match entry with
                        | .obj entryObject =>
                            Lean.Json.mkObj <|
                              entryObject.toList.map fun (entryKey, entryValue) =>
                                if entryKey == "message" then
                                  (entryKey,
                                    .str (encodeFrame
                                      (.message_end (.user userMessage) none)))
                                else
                                  (entryKey, entryValue)
                        | other => other
                      (key, .arr updated)
                  | other => (key, other)
                else
                  (key, value)
        | other => other
      let refusalAssertions : List Assertion :=
        [ refusalAssertion "removed nextId refuses naming the session snapshot context"
            missingNextId,
          refusalAssertion
            "non-assistant embedded frame refuses naming the session snapshot context"
            nonAssistantSnapshot ]
      let caveatAssertions : List Assertion :=
        match buildState 1 with
        | .error message =>
            [ checkBool "contentIndex-1 state builds" false message ]
        | .ok caveatState =>
            let caveatProjected : SessionDriverState :=
              { caveatState with events := [], parseErrors := [] }
            let caveatEntries :=
              AssistantMessageAccumulator.snapshot caveatState.engine.messageAssembly
            let caveatOriginalAssemble :=
              AssistantMessageAccumulator.assemble? caveatState.engine.messageAssembly
                (some "msg-1")
            match Session.restore (Session.snapshot caveatState) with
            | .error err =>
                [ checkBool "contentIndex-1 snapshot restores to ok" false
                    s!"error={reprStr err}" ]
            | .ok caveatRestored =>
                let caveatRestoredEntries :=
                  AssistantMessageAccumulator.snapshot caveatRestored.engine.messageAssembly
                let caveatRestoredAssemble :=
                  AssistantMessageAccumulator.assemble? caveatRestored.engine.messageAssembly
                    (some "msg-1")
                let equalityAssertions : List Assertion :=
                  match caveatOriginalAssemble, caveatRestoredAssemble with
                  | some c0, some c1 =>
                      [ checkEq "contentIndex-1 restored snapshot entry list equals original"
                          caveatRestoredEntries caveatEntries accumulatorEntriesStr,
                        checkBool "contentIndex-1 restore is assemble?-equal per entry"
                          (c1 == c0)
                          s!"restored={assembledMessageStr (some c1)} original={assembledMessageStr (some c0)}" ]
                  | _, _ =>
                      [ checkBool
                          "contentIndex-1 original and restored assemble? both return msg-1"
                          false
                          s!"original={assembledMessageStr caveatOriginalAssemble} restored={assembledMessageStr caveatRestoredAssemble}" ]
                equalityAssertions ++
                  [ checkBool
                      "contentIndex-1 restored state is not BEq-equal to projected original"
                      (!(caveatRestored == caveatProjected))
                      s!"restored={stateBrief caveatRestored} projected={stateBrief caveatProjected}" ]
      report "SS47" none
        (honestAssertions ++ framingAssertions ++ refusalAssertions ++ caveatAssertions)

private def runSS47b : IO Nat := do
  let advertisedLimit : Int := 2097152
  let advertisedCap : Int := 67108864
  let readyFrame : Frame :=
    .ready (some 1) (some [1, 2]) (some advertisedLimit) (some advertisedCap)
      (some true)
  let hugeText : String := String.ofList (List.replicate 1100000 'a')
  let promptParams : PromptParams :=
    { message := "work", images := none, streamingBehavior := none }
  let startMessage : AssistantMessage :=
    { streamMessage "" 0 none with content := [] }
  let partialStart := streamMessage "" 0 none
  let partialHuge := streamMessage hugeText 0 none
  let buildState : Except String SessionDriverState := do
    let readyStep ← stepOk SessionDriverState.new readyFrame
    let (_, stSubmitted) ← submitOk readyStep.state (.prompt promptParams)
    let startStep ← stepOk stSubmitted
      (.message_start (.assistant startMessage) (some "msg-1"))
    let textStartStep ← stepOk startStep.state
      (.message_update (.assistant partialStart)
        (.textStart 0 partialStart) (some "msg-1"))
    let deltaStep ← stepOk textStartStep.state
      (.message_update (.assistant partialHuge)
        (.textDelta 0 hugeText partialHuge) (some "msg-1"))
    pure deltaStep.state
  match buildState with
  | .error message => report "SS47b" (some message) []
  | .ok st =>
      let originalSnapshot := Session.snapshot st
      let projected : SessionDriverState := { st with events := [], parseErrors := [] }
      let fixtureAssertions : List Assertion :=
        [ checkEq "advertised ready records the advertised frame limit"
            st.engine.maxFrameBytes 2097152 toString,
          checkBool "in-flight assembly text exceeds the default frame limit"
            (hugeText.length > defaultMaxFrameBytes)
            s!"textLength={hugeText.length} defaultLimit={defaultMaxFrameBytes}",
          checkBool "in-flight assembly is held for msg-1"
            ((AssistantMessageAccumulator.assemble? st.engine.messageAssembly
              (some "msg-1")).isSome)
            s!"entries={AssistantMessageAccumulator.snapshot st.engine.messageAssembly |>.length}" ]
      let roundTripAssertions : List Assertion :=
        match Session.restore originalSnapshot with
        | .error err =>
            [ checkBool "advertised-limit snapshot restores to ok" false
                s!"error={reprStr err}",
              checkBool "advertised-limit restore full-state BEq round-trip" false
                s!"restore refused: {reprStr err}" ]
        | .ok restored =>
            [ checkBool "advertised-limit snapshot restores to ok" true "restored",
              checkEq "advertised-limit restore full-state BEq round-trip"
                restored projected stateBrief ]
      report "SS47b" none (fixtureAssertions ++ roundTripAssertions)

private def runSS48 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiate1Bytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let getState2Bytes ← readBytes "response_get_state_2.jsonl"
  let requestedSessionId : String := "sess-1"
  let budget := 5000
  let setupScript : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiate1Bytes)),
      .write (.ok ()),
      .read (.ok (lineRead getState2Bytes)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let setupProgram :
      ScriptM (List Assertion × Option SessionDriverState) := do
    match ← handshakeM with
    | .error err =>
        pure ([checkBool "handshake succeeds" false
          (sessionResultStr (.error err))], none)
    | .ok s0 =>
        match ← sendM s0 .get_state with
        | .error err =>
            pure ([checkBool "send get_state succeeds" false
              (sessionResultStr (.error err))], none)
        | .ok s1 =>
            match ← pumpM s1 with
            | .error err =>
                pure ([checkBool "pump get_state response succeeds" false
                  (pumpResultStr (.error err))], none)
            | .ok (_, s2) =>
                match ← teardownM budget s2 with
                | .error err =>
                    pure ([checkBool "teardown succeeds" false
                      (sessionResultStr (.error err))], none)
                | .ok torn =>
                    pure
                      ([checkBool "setup builds a torn-down state"
                          (torn.tornDown && !torn.stretchOpen)
                          s!"tornDown={torn.tornDown} stretchOpen={torn.stretchOpen}"],
                       some torn)
  let attachScript : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()) ]
  let ((setupAssertions, tornState), setupSt) ← runScript setupProgram setupScript
  match tornState with
  | none =>
      let missing := checkBool "torn-down setup produced a state" false
        (match setupSt.setupError with
          | some message => s!"setup failure: {message}"
          | none => "setup returned no state")
      report "SS48" setupSt.setupError (setupAssertions ++ [missing])
  | some torn =>
      let attachProgram : ScriptM (List Assertion) := do
        match ← attachM requestedSessionId torn with
        | .ok state => do
            let current ← get
            pure
              [ checkBool "attach on a torn-down state must refuse" false
                  s!"returned ok({stateBrief state}) log={actionsStr current.log}",
                checkEq "attach on torn-down state runs no hook"
                  current.log ([] : List ScriptAction) actionsStr ]
        | .error err => do
            let current ← get
            let attachLog := current.log
            let controlResult ← sendM torn .abort
            let afterControl ← get
            let controlRefused :=
              match controlResult with
              | .error (.submissionAfterTeardown) => true
              | _ => false
            pure
              [ checkEq "attach on torn-down state refuses with submissionAfterTeardown"
                  err .submissionAfterTeardown (fun e => reprStr e),
                checkEq "attach on torn-down state runs no hook"
                  attachLog ([] : List ScriptAction) actionsStr,
                checkEq "attach refusal calls closeStdin zero times"
                  (closeStdinCount attachLog) 0 toString,
                checkEq "attach refusal calls terminate zero times"
                  (terminateCount attachLog) 0 toString,
                checkBool "control send abort on torn-down state refuses typed"
                  controlRefused (sessionResultStr controlResult),
                checkEq "control send refusal runs no hook"
                  afterControl.log attachLog actionsStr ]
      let (assertions, attachSt) ← runScript attachProgram attachScript
      let setupError := mergeSetupErrors [setupSt, attachSt]
      report "SS48" setupError (setupAssertions ++ assertions)

private def runSS49 : IO Nat := do
  let ack ← loadFrame "response_prompt_ack_1.jsonl"
  let promptResultBytes ← readBytes "prompt_result_completed_1.jsonl"
  let requestedId : String := "1"
  let promptP := messageParams "await-completion"
  let script : List ScriptEntry :=
    [ .read (.ok (lineRead promptResultBytes)) ]
  let program : ScriptM (List Assertion) := do
    match Session.submit SessionDriverState.new (.prompt promptP) with
    | .error error =>
        pure [checkBool "submit prompt succeeds" false (reprStr error)]
    | .ok (submittedFrame, submitted) =>
        match Session.step submitted ack with
        | .error error =>
            pure [checkBool "step prompt ack succeeds" false (reprStr error)]
        | .ok acked =>
            let submittedIdMatches :=
              frameId? submittedFrame == some requestedId
            withOk "consume the prompt ack"
              (awaitCompletionM requestedId acked.state) fun (ackEvent, afterAck) => do
              let afterFirst ← get
              let firstAssertions : List Assertion :=
                [ checkBool "submitted prompt carries the requested correlation id"
                    submittedIdMatches (reprStr (frameId? submittedFrame)),
                  checkEq "first awaitCompletion returns completed for requested id"
                    ackEvent (.completed requestedId "prompt" ack)
                    (fun event => eventsStr [event]),
                  checkEq "first awaitCompletion reads no hook"
                    afterFirst.log ([] : List ScriptAction) actionsStr ]
              withOk "await the prompt completion after its ack was consumed"
                (awaitCompletionM requestedId afterAck)
                fun (completionEvent, afterResult) => do
                let afterSecond ← get
                let completionBindings : List Assertion :=
                  match completionEvent with
                  | .promptCompleted returnedId completion =>
                      [ checkEq "second awaitCompletion binds returned prompt id to requested id"
                          returnedId requestedId (fun s => reprStr s),
                        checkEq "second awaitCompletion returns completed prompt result"
                          completion (.result true .completed none)
                          (fun c => completionStr c) ]
                  | other =>
                      [ checkBool "second awaitCompletion returns promptCompleted"
                          false (eventsStr [other]) ]
                let secondAssertions : List Assertion :=
                  [ checkEq "second awaitCompletion returns promptCompleted for requested id"
                      completionEvent
                      (.promptCompleted requestedId (.result true .completed none))
                      (fun event => eventsStr [event]),
                    checkEq "second awaitCompletion reads exactly one scripted line"
                      afterSecond.log
                      ([.readChunk none] : List ScriptAction) actionsStr ]
                match ← awaitCompletionM requestedId afterResult with
                | .ok (event, _) => do
                    let afterThird ← get
                    pure (firstAssertions ++ completionBindings ++ secondAssertions ++
                      [ checkBool
                          "third awaitCompletion after consumed promptCompleted refuses"
                          false
                          s!"returned ok({eventsStr [event]}) log={actionsStr afterThird.log}" ])
                | .error error => do
                    let afterThird ← get
                    let thirdIdBound : Bool :=
                      match error with
                      | .completionAlreadyFinished returnedId =>
                          returnedId == requestedId
                      | _ => false
                    pure (firstAssertions ++ completionBindings ++ secondAssertions ++
                      [ checkBool
                          "third awaitCompletion refuses completionAlreadyFinished for requested id"
                          thirdIdBound (reprStr error),
                        checkEq "third awaitCompletion raises completionAlreadyFinished for requested id"
                          error (.completionAlreadyFinished requestedId)
                          (fun err => reprStr err),
                        checkEq "third awaitCompletion reads no additional hook"
                          afterThird.log afterSecond.log actionsStr ])
  let (assertions, st) ← runScript program script
  report "SS49" st.setupError assertions

private def runSS50 : IO Nat := do
  let abort1 ← loadFrame "response_abort_1.jsonl"
  let getState2 ← loadFrame "response_get_state_2.jsonl"
  let steer3 ← loadFrame "response_steer_3.jsonl"
  let steerParams : SteerParams := { message := "go", images := none }
  let setup : Except String (Frame × Frame × Frame × SessionDriverState) := do
    let (abortFrame, s1) ← submitOk SessionDriverState.new .abort
    let stepped1 ← stepOk s1 abort1
    let stepped2 ← stepOk stepped1.state abort1
    let (getStateFrame, s3) ← submitOk stepped2.state .get_state
    let stepped3 ← stepOk s3 getState2
    let (steerFrame, s5) ← submitOk stepped3.state (.steer steerParams)
    let stepped4 ← stepOk s5 steer3
    pure (abortFrame, getStateFrame, steerFrame, stepped4.state)
  let program : ScriptM (List Assertion) := do
    match setup with
    | .error message =>
        pure [checkBool "scripted queue setup succeeds" false message]
    | .ok (abortFrame, getStateFrame, steerFrame, queued) => do
        let initialLog ← get
        let initialAssertions : List Assertion :=
          [ checkEq "submitted abort frame carries id 1"
              abortFrame (.abort (some "1")) (fun f => encodeFrame f),
            checkEq "submitted get_state frame carries id 2"
              getStateFrame (.get_state (some "2")) (fun f => encodeFrame f),
            checkEq "submitted steer frame carries id 3"
              steerFrame (.steer (some "3") steerParams) (fun f => encodeFrame f),
            checkEq "queue holds completed, stale, and later completions in order"
              queued.events
              [ .completed "1" "abort" abort1,
                .staleCompletion "1" "abort" abort1,
                .completed "2" "get_state" getState2,
                .completed "3" "steer" steer3 ]
              eventsStr,
            checkEq "initial hook action log is empty"
              initialLog.log ([] : List ScriptAction) actionsStr ]
        match ← awaitCompletionM "1" queued with
        | .error err =>
            pure (initialAssertions ++
              [ checkBool "first awaitCompletion returns queued id1 completion"
                  false (reprStr err) ])
        | .ok (firstEvent, afterFirst) => do
            let afterFirstLog ← get
            let firstAssertions : List Assertion :=
              [ checkEq "first awaitCompletion returns queued id1 completion"
                  firstEvent (.completed "1" "abort" abort1)
                  (fun event => eventsStr [event]),
                checkEq "first awaitCompletion removes only the id1 completion"
                  afterFirst.events
                  [ .staleCompletion "1" "abort" abort1,
                    .completed "2" "get_state" getState2,
                    .completed "3" "steer" steer3 ]
                  eventsStr,
                checkEq "first awaitCompletion calls no hook"
                  afterFirstLog.log ([] : List ScriptAction) actionsStr ]
            match ← awaitCompletionM "1" afterFirst with
            | .ok (secondEvent, _) =>
                pure (initialAssertions ++ firstAssertions ++
                  [ checkBool "second awaitCompletion refuses stale-only id1"
                      false s!"returned ok({eventsStr [secondEvent]})" ])
            | .error secondErr => do
                let afterSecondLog ← get
                let secondAssertions : List Assertion :=
                  [ checkEq "second awaitCompletion returns completionAlreadyFinished id1"
                      secondErr (.completionAlreadyFinished "1")
                      (fun err => reprStr err),
                    checkEq "stale event never satisfies awaitCompletion"
                      afterFirst.events
                      [ .staleCompletion "1" "abort" abort1,
                        .completed "2" "get_state" getState2,
                        .completed "3" "steer" steer3 ]
                      eventsStr,
                    checkEq "second awaitCompletion calls no hook"
                      afterSecondLog.log afterFirstLog.log actionsStr ]
                let completedPredicate : SessionEvent → Bool := fun event =>
                  match event with
                  | .completed _ _ _ => true
                  | _ => false
                match ← awaitEventM completedPredicate afterFirst with
                | .error err =>
                    pure (initialAssertions ++ firstAssertions ++ secondAssertions ++
                      [ checkBool "first awaitEvent returns next completed event"
                          false (reprStr err) ])
                | .ok (event2, afterEvent2) => do
                    let afterEvent2Log ← get
                    let thirdAssertions : List Assertion :=
                      [ checkEq "first awaitEvent returns id2 completion next"
                          event2 (.completed "2" "get_state" getState2)
                          (fun event => eventsStr [event]),
                        checkEq "first awaitEvent removes only id2 completion"
                          afterEvent2.events
                          [ .staleCompletion "1" "abort" abort1,
                            .completed "3" "steer" steer3 ]
                          eventsStr,
                        checkEq "first awaitEvent calls no hook"
                          afterEvent2Log.log afterFirstLog.log actionsStr ]
                    match ← awaitEventM completedPredicate afterEvent2 with
                    | .error err =>
                        pure (initialAssertions ++ firstAssertions ++ secondAssertions ++
                          thirdAssertions ++
                          [ checkBool "second awaitEvent returns id3 completion"
                              false (reprStr err) ])
                    | .ok (event3, afterEvent3) => do
                        let afterEvent3Log ← get
                        let fourthAssertions : List Assertion :=
                          [ checkEq "second awaitEvent returns id3 completion next"
                              event3 (.completed "3" "steer" steer3)
                              (fun event => eventsStr [event]),
                            checkEq "second awaitEvent leaves exactly the stale id1 event"
                              afterEvent3.events
                              [.staleCompletion "1" "abort" abort1]
                              eventsStr,
                            checkEq "second awaitEvent calls no hook"
                              afterEvent3Log.log afterFirstLog.log actionsStr ]
                        pure (initialAssertions ++ firstAssertions ++ secondAssertions ++
                          thirdAssertions ++ fourthAssertions)
  let (assertions, st) ← runScript program []
  report "SS50" st.setupError assertions

private def runSS51 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAck2 ← loadFrame "response_prompt_ack_2.jsonl"
  let promptResult2 ← loadFrame "prompt_result_settled_2.jsonl"
  let aapResp3 ← loadFrame "response_abort_and_prompt_3.jsonl"
  let promptResult3Frame ← loadFrame "prompt_result_settled_3.jsonl"
  let promptResult3Bytes ← readBytes "prompt_result_settled_3.jsonl"
  let requestedId : String := "3"
  let promptParams := messageParams "first"
  let aapParams : AbortAndPromptParams := { message := "second", images := none }
  let expectedHandshakeLog : List ScriptAction :=
    [ .spawn,
      .readChunk none,
      .write (writeBytes (.negotiate_protocol (some "1")
        { protocolVersion := 2 })),
      .readChunk none ]
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .read (.ok (lineRead promptResult3Bytes)) ]
  let program : ScriptM (List Assertion) := do
    withOk "handshake succeeds" (handshakeM) fun s0 => do
      match Session.submit s0 (.prompt promptParams) with
      | .error err =>
          pure [checkBool "submit first prompt succeeds" false (reprStr err)]
      | .ok (promptFrame, s1) =>
          match Session.step s1 promptAck2 with
          | .error err =>
              pure [checkBool "step first prompt ack succeeds" false (reprStr err)]
          | .ok ackStep =>
              match Session.step ackStep.state promptResult2 with
              | .error err =>
                  pure [checkBool "step first settlement succeeds" false (reprStr err)]
              | .ok settleStep =>
                  match Session.submit settleStep.state (.abort_and_prompt aapParams) with
                  | .error err =>
                      pure [checkBool "submit abort_and_prompt succeeds" false (reprStr err)]
                  | .ok (aapFrame, s3) =>
                      match Session.step s3 aapResp3 with
                      | .error err =>
                          pure [checkBool "step abort_and_prompt response succeeds"
                            false (reprStr err)]
                      | .ok aapStep => do
                          let beforeWait ← get
                          let bufferedEvents : List SessionEvent :=
                            [ .completed "1" "negotiate_protocol" negotiateResp,
                              .completed "2" "prompt" promptAck2,
                              .promptCompleted "2" (.result true .completed none),
                              .settled,
                              .completed requestedId "abort_and_prompt" aapResp3 ]
                          let preAssertions : List Assertion :=
                            [ checkEq "first prompt frame carries id 2"
                                promptFrame (.prompt (some "2") promptParams)
                                (fun f => encodeFrame f),
                              checkEq "abort_and_prompt frame carries requested id 3"
                                aapFrame (.abort_and_prompt (some requestedId) aapParams)
                                (fun f => encodeFrame f),
                              checkEq "fixture settlement frame carries requested id 3"
                                (frameId? promptResult3Frame) (some requestedId)
                                (fun o => reprStr o),
                              checkEq "abort_and_prompt response completes id3"
                                aapStep.events
                                [.completed requestedId "abort_and_prompt" aapResp3]
                                eventsStr,
                              checkBool "requested id is active stretch opener before wait"
                                (aapStep.state.stretchOpen
                                  && aapStep.state.stretchOpeners == [requestedId]
                                  && !aapStep.state.engine.settled)
                                s!"stretchOpen={aapStep.state.stretchOpen} openers={reprStr aapStep.state.stretchOpeners} settled={aapStep.state.engine.settled}",
                              checkEq "old settled event is buffered before invocation"
                                aapStep.state.events bufferedEvents eventsStr,
                              checkEq "one old settlement is buffered"
                                (settledCount aapStep.state.events) 1 toString,
                              checkEq "pre-wait hook log is the handshake only"
                                beforeWait.log expectedHandshakeLog actionsStr ]
                          match ← awaitPromptSettlementM requestedId aapStep.state with
                          | .error err =>
                              pure (preAssertions ++
                                [ checkBool "awaitPromptSettlement returns new settlement"
                                    false (sessionResultStr (.error err)) ])
                          | .ok (settledEvent, afterWait) => do
                              let afterWaitState ← get
                              let expectedAfterEvents : List SessionEvent :=
                                bufferedEvents ++
                                  [.promptCompleted requestedId (.result true .completed none)]
                              let postAssertions : List Assertion :=
                                [ checkEq "wait returns the new settled event"
                                    settledEvent .settled
                                    (fun event => eventsStr [event]),
                                  checkEq "old settlement and id3 prompt completion remain in order"
                                    afterWait.events expectedAfterEvents eventsStr,
                                  checkEq "old settled remains once and new settled is consumed"
                                    (settledCount afterWait.events) 1 toString,
                                  checkEq "id2 prompt completion remains counted once"
                                    (promptCompletedCount "2" afterWait.events) 1 toString,
                                  checkEq "id3 prompt completion is present and counted once"
                                    (promptCompletedCount requestedId afterWait.events) 1
                                    toString,
                                  checkEq "returned id3 promptCompleted binds its payload"
                                    (afterWait.events.filter fun event =>
                                      match event with
                                      | .promptCompleted eventId _ =>
                                          eventId == requestedId
                                      | _ => false)
                                    [.promptCompleted requestedId (.result true .completed none)]
                                    eventsStr,
                                  checkBool "returned stretch and openers are closed"
                                    (!afterWait.stretchOpen
                                      && afterWait.stretchOpeners == [])
                                    s!"stretchOpen={afterWait.stretchOpen} openers={reprStr afterWait.stretchOpeners}",
                                  checkBool "returned engine settled flag reflects closure"
                                    afterWait.engine.settled
                                    s!"settled={afterWait.engine.settled}",
                                  checkEq "wait performs exactly one scripted read"
                                    afterWaitState.log
                                    (expectedHandshakeLog ++ [.readChunk none])
                                    actionsStr ]
                              pure (preAssertions ++ postAssertions)
  let (assertions, st) ← runScript program script
  report "SS51" st.setupError assertions

private def runSS52 : IO Nat := do
  let failureBytes ← readBytes "response_prompt_failure_1.jsonl"
  let failureFrame ← loadFrame "response_prompt_failure_1.jsonl"
  let requestedId : String := "1"
  let promptParams := messageParams "rejected"
  let script : List ScriptEntry :=
    [ .read (.ok (lineRead failureBytes)) ]
  let program : ScriptM (List Assertion) := do
    match Session.submit SessionDriverState.new (.prompt promptParams) with
    | .error err =>
        pure [checkBool "submit active prompt succeeds" false (reprStr err)]
    | .ok (promptFrame, active) => do
        let beforeWait ← get
        let preAssertions : List Assertion :=
          [ checkEq "submitted prompt frame carries requested id 1"
              promptFrame (.prompt (some requestedId) promptParams)
              (fun f => encodeFrame f),
            checkBool "requested id is the active stretch opener before wait"
              (active.stretchOpen && active.stretchOpeners == [requestedId])
              s!"stretchOpen={active.stretchOpen} openers={reprStr active.stretchOpeners}",
            checkEq "fixture rejection response id binds to requested id"
              (frameId? failureFrame) (some requestedId) (fun o => reprStr o),
            checkEq "no hook action before the wait"
              beforeWait.log ([] : List ScriptAction) actionsStr ]
        match ← awaitPromptSettlementM requestedId active with
        | .ok (event, _) => do
            let afterWait ← get
            pure (preAssertions ++
              [ checkBool "rejected active prompt must not return a settlement"
                  false s!"returned ok({eventsStr [event]}) log={actionsStr afterWait.log}" ])
        | .error err => do
            let afterWait ← get
            let expectedError : SessionError :=
              .promptRejected requestedId (some "rejected") (some "context_full")
            let postAssertions : List Assertion :=
              [ checkEq "rejected active prompt raises typed promptRejected"
                  err expectedError (fun e => reprStr e),
                checkEq "rejected prompt wait reads exactly one scripted line"
                  afterWait.log ([.readChunk none] : List ScriptAction) actionsStr,
                checkEq "rejected prompt wait performs exactly one read"
                  afterWait.log.length 1 toString ]
            pure (preAssertions ++ postAssertions)
  let (assertions, st) ← runScript program script
  report "SS52" st.setupError assertions

private def runSS53 : IO Nat := do
  let abort1 ← loadFrame "response_abort_1.jsonl"
  let requestedId : String := "1"
  let budget := 5000
  let predicate : SessionEvent → Bool := fun event =>
    match event with
    | .completed eventId _ _ => eventId == requestedId
    | _ => false
  let script : List ScriptEntry :=
    [ .read (.ok .eof),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let program : ScriptM (List Assertion) := do
    let eofAssertions ←
      match ← awaitEventM predicate SessionDriverState.new with
      | .ok (event, _) => do
          let afterEof ← get
          pure
            [ checkBool "bounded EOF awaitEvent must refuse awaitEndOfStream"
                false
                s!"returned ok({eventsStr [event]}) log={actionsStr afterEof.log}" ]
      | .error err => do
          let afterEof ← get
          pure
            [ checkEq "bounded EOF awaitEvent raises awaitEndOfStream"
                err (.awaitEndOfStream) (fun e => reprStr e),
              checkEq "bounded EOF awaitEvent reads exactly one scripted line"
                afterEof.log ([.readChunk none] : List ScriptAction) actionsStr,
              checkEq "bounded EOF awaitEvent performs exactly one read"
                afterEof.log.length 1 toString ]
    match Session.submit SessionDriverState.new .abort with
    | .error err =>
        pure (eofAssertions ++
          [ checkBool "submit abort succeeds" false (reprStr err) ])
    | .ok (abortFrame, s1) =>
        match Session.step s1 abort1 with
        | .error err =>
            pure (eofAssertions ++
              [ checkBool "step abort response succeeds" false (reprStr err) ])
        | .ok firstStep => do
            let beforeControl ← get
            let frameAssertions : List Assertion :=
              [ checkEq "submitted abort frame carries requested id 1"
                  abortFrame (.abort (some requestedId))
                  (fun f => encodeFrame f),
                checkEq "hook action log before affirmative control is the bounded EOF read"
                  beforeControl.log ([.readChunk none] : List ScriptAction) actionsStr ]
            match ← awaitEventM predicate firstStep.state with
            | .error err =>
                pure (eofAssertions ++ frameAssertions ++
                  [ checkBool "affirmative control awaitEvent returns completed id1"
                      false (reprStr err) ])
            | .ok (controlEvent, afterControl) => do
                let controlLog ← get
                let controlAssertions : List Assertion :=
                  [ checkEq "affirmative control returns completed id1"
                      controlEvent (.completed requestedId "abort" abort1)
                      (fun event => eventsStr [event]),
                    checkEq "affirmative control consumes the completed event"
                      afterControl.events ([] : List SessionEvent) eventsStr,
                    checkEq "affirmative control calls no hook"
                      controlLog.log beforeControl.log actionsStr ]
                match Session.step afterControl abort1 with
                | .error err =>
                    pure (eofAssertions ++ frameAssertions ++ controlAssertions ++
                      [ checkBool "duplicate abort response surfaces stale"
                          false (reprStr err) ])
                | .ok staleStep => do
                    let staleAssertions : List Assertion :=
                      [ checkEq "duplicate abort response leaves only stale id1"
                          staleStep.state.events
                          [.staleCompletion requestedId "abort" abort1]
                          eventsStr ]
                    match ← teardownM budget staleStep.state with
                    | .error err =>
                        pure (eofAssertions ++ frameAssertions ++ controlAssertions ++
                          staleAssertions ++
                          [ checkBool "teardown over scripted EOF succeeds"
                              false (sessionResultStr (.error err)) ])
                    | .ok torn => do
                        let afterTeardown ← get
                        let teardownAssertions : List Assertion :=
                          [ checkBool "teardown returns a torn-down state"
                              (torn.tornDown && !torn.stretchOpen)
                              (stateBrief torn),
                            checkEq "teardown action log closes stdin, reads EOF, terminates"
                              afterTeardown.log
                              ([ .readChunk none,
                                 .closeStdin,
                                 .readChunk (some budget),
                                 .terminate ]
                                : List ScriptAction)
                              actionsStr,
                            checkEq "closeStdin called once during teardown"
                              (closeStdinCount afterTeardown.log) 1 toString,
                            checkEq "terminate called once during teardown"
                              (terminateCount afterTeardown.log) 1 toString,
                            checkEq "stale event remains queued in torn-down state"
                              torn.events
                              [.staleCompletion requestedId "abort" abort1]
                              eventsStr ]
                        match ← awaitEventM predicate torn with
                        | .ok (event, _) => do
                            let afterWait ← get
                            pure (eofAssertions ++ frameAssertions ++
                              controlAssertions ++ staleAssertions ++ teardownAssertions ++
                              [ checkBool "awaitEvent after teardown must refuse typed"
                                  false
                                  s!"returned ok({eventsStr [event]}) log={actionsStr afterWait.log}" ])
                        | .error err => do
                            let afterWait ← get
                            let refusalAssertions : List Assertion :=
                              [ checkEq "awaitEvent after teardown raises awaitAfterTeardown"
                                  err (.awaitAfterTeardown) (fun e => reprStr e),
                                checkEq "post-teardown await performs no hook action"
                                  afterWait.log afterTeardown.log actionsStr,
                                checkEq "stale event remains queued after refusal"
                                  torn.events
                                  [.staleCompletion requestedId "abort" abort1]
                                  eventsStr ]
                            pure (eofAssertions ++ frameAssertions ++
                              controlAssertions ++ staleAssertions ++
                              teardownAssertions ++ refusalAssertions)
  let (assertions, st) ← runScript program script
  report "SS53" st.setupError assertions

/-- Pump `count` scripted lines, collecting each pump's result in order. -/
private def pumpCount (count : Nat) (state : SessionDriverState) :
    ScriptM (Except SessionError (List SessionPump × SessionDriverState)) := do
  match count with
  | 0 => pure (.ok ([], state))
  | remaining + 1 =>
      match ← pumpM state with
      | .error err => pure (.error err)
      | .ok (out, next) =>
          match ← pumpCount remaining next with
          | .error err => pure (.error err)
          | .ok (outs, final) => pure (.ok (out :: outs, final))

private def runSS54 : IO Nat := do
  let readyBytes ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_1.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_1.jsonl"
  let promptAck ← loadFrame "response_prompt_ack_2.jsonl"
  let promptResult ← loadFrame "prompt_result_settled_2.jsonl"
  let startMessage : AssistantMessage :=
    { streamMessage "" 0 none with content := [] }
  let partialMessage (text : String) := streamMessage text 0 none
  let event (text : String) : AssistantMessageEvent :=
    .textDelta 0 text (partialMessage text)
  let endMessage (text : String) := streamMessage text 0 (some 20.0)
  let assistantFrames (text messageId : String) : List Frame :=
    [ .message_start (.assistant startMessage) (some messageId),
      .message_update (.assistant (partialMessage text)) (event text) (some messageId),
      .message_end (.assistant (endMessage text)) (some messageId) ]
  let toolResult : ToolResultMessage :=
    { toolCallId := "call-1"
      toolName := "lookup"
      content := [.text { text := "found", textSignature := none }]
      details := some (Lean.Json.mkObj
        [("items", .arr #[Lean.Json.mkObj [("id", .str "a")]]), ("next", .null)])
      isError := false
      attribution := none
      prunedAt := none
      useless := none
      noop := none
      timestamp := 30.0 }
  let frames : List Frame :=
    [promptAck] ++ assistantFrames "checking" "msg-1" ++
      [ .message_start (.toolResult toolResult) (some "msg-2"),
        .message_end (.toolResult toolResult) (some "msg-2") ] ++
      assistantFrames "done" "msg-3" ++ [promptResult]
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (lineRead readyBytes)),
      .write (.ok ()),
      .read (.ok (lineRead negotiateRespBytes)),
      .write (.ok ()) ] ++
      frames.map (fun frame => .read (.ok (lineRead (lineBytes frame))))
  let pumpedEvents : List (List SessionEvent) :=
    [ [.completed "2" "prompt" promptAck],
      [],
      [.messageDelta (some "msg-1") (event "checking")],
      [.messageDelivered (some "msg-1") (.assistant (endMessage "checking"))],
      [],
      [.messageDelivered (some "msg-2") (.toolResult toolResult)],
      [],
      [.messageDelta (some "msg-3") (event "done")],
      [.messageDelivered (some "msg-3") (.assistant (endMessage "done"))],
      [.promptCompleted "2" (.result true .completed none), .settled] ]
  let program : ScriptM (List Assertion) :=
    withOk "handshake succeeds" (handshakeM) fun s0 =>
      withOk "send prompt succeeds" (sendM s0 (.prompt (messageParams "look up")))
        fun s1 =>
        withOk "pump tool loop succeeds" (pumpCount frames.length s1)
          fun (outs, final) =>
          pure
            [ checkEq "each pump emits exactly its frame's events"
                outs (pumpedEvents.map (fun events => .line events []))
                (fun outs => String.intercalate "; " (outs.map pumpStr)),
              checkEq "queued events deliver the tool result once, in frame order"
                final.events
                (.completed "1" "negotiate_protocol" negotiateResp ::
                  pumpedEvents.flatten)
                eventsStr ]
  let (assertions, st) ← runScript program script
  report "SS54" st.setupError assertions

private def run : IO UInt32 := do
  let mut failures := 0
  failures := failures + (← machineSubstrateSmoke)
  failures := failures + (← runSS1)
  failures := failures + (← runSS2)
  failures := failures + (← runSS3)
  failures := failures + (← runSS4)
  failures := failures + (← runSS5)
  failures := failures + (← runSS6)
  failures := failures + (← runSS7)
  failures := failures + (← runSS8)
  failures := failures + (← runSS9)
  failures := failures + (← runSS10)
  failures := failures + (← runSS11)
  failures := failures + (← runSS12)
  failures := failures + (← runSS13)
  failures := failures + (← runSS14)
  failures := failures + (← runSS15)
  failures := failures + (← runSS16)
  failures := failures + (← runSS17)
  failures := failures + (← runSS18)
  failures := failures + (← runSS19)
  failures := failures + (← runSS20)
  failures := failures + (← runSS21)
  failures := failures + (← runSS22)
  failures := failures + (← runSS23)
  failures := failures + (← runSS24)
  failures := failures + (← runSS25)
  failures := failures + (← runSS26)
  failures := failures + (← runSS27)
  failures := failures + (← runSS28)
  failures := failures + (← runSS29)
  failures := failures + (← runSS30)
  failures := failures + (← runSS31)
  failures := failures + (← runSS32)
  failures := failures + (← runSS33)
  failures := failures + (← runSS34)
  failures := failures + (← runSS35)
  failures := failures + (← runSS36)
  failures := failures + (← runSS37)
  failures := failures + (← runSS38)
  failures := failures + (← runSS39)
  failures := failures + (← runSS40)
  failures := failures + (← runSS41)
  failures := failures + (← runSS42)
  failures := failures + (← runSS43)
  failures := failures + (← runSS44)
  failures := failures + (← runSS45)
  failures := failures + (← runSS46)
  failures := failures + (← runSS47)
  failures := failures + (← runSS47b)
  failures := failures + (← runSS48)
  failures := failures + (← runSS49)
  failures := failures + (← runSS50)
  failures := failures + (← runSS51)
  failures := failures + (← runSS52)
  failures := failures + (← runSS53)
  failures := failures + (← runSS54)
  if failures == 0 then
    IO.println "session checks: all passed"
    pure 0
  else
    IO.println s!"session checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
