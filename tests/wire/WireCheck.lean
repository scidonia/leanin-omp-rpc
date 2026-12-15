import OmpRpc.Message
import OmpRpc.Value
import OmpRpc.Wire

/-! Executed checks for the `OmpRpc.Wire` JSONL codec. Every check drives the public
`decodeFrame` and `encodeFrame` entry points and exits nonzero on any mismatch. -/

private instance : Repr Frame where
  reprPrec frame _ := Std.Format.text (encodeFrame frame)

private instance : Repr Lean.Json where
  reprPrec json _ := Std.Format.text (Lean.Json.compress json)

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

private def stripLastNewline (b : ByteArray) : ByteArray :=
  if b.size > 0 && b.get! (b.size - 1) == 10 then b.extract 0 (b.size - 1) else b

private def readText (name : String) : IO String := do
  let s ← IO.FS.readFile (System.FilePath.mk s!"fixtures/{name}")
  pure (stripNewline s)

private def readBytes (name : String) : IO ByteArray := do
  let b ← IO.FS.readBinFile (System.FilePath.mk s!"fixtures/{name}")
  pure (stripLastNewline b)

private def jInt (n : Int) : Lean.Json := Lean.Json.num (Lean.JsonNumber.fromInt n)

private def parseJson? (s : String) : Option Lean.Json :=
  match Lean.Json.parse s with
  | .ok j => some j
  | .error _ => none

private def sampleCost : ModelCost :=
  { input := 1.0, output := 2.0, cacheRead := 0.25, cacheWrite := 0.5 }

private def sampleThinkingConfig : ThinkingConfig :=
  {
    mode := "auto",
    efforts := [.minimal, .low, .medium, .high, .xhigh, .max, .persistent],
    defaultLevel := some .high,
    effortMap := some [("a", "b")],
    supportsDisplay := some true,
    prefixBinding := some false,
    effortRouting := some [("c", "d")],
    effortBudgets := some [("high", 1000.0)],
    suppressWhenOff := some true,
    requiresEffort := some false
  }

private def sampleModelInfo : ModelInfo :=
  {
    id := "m1",
    name := "Model One",
    api := "openai-completions",
    provider := "p1",
    baseUrl := "https://example.invalid",
    reasoning := true,
    input := ["text", "image"],
    cost := sampleCost,
    contextWindow := some 200000,
    maxTokens := some 8192,
    headers := some [("a", "1"), ("b", "2")],
    premiumMultiplier := some 1.5,
    preferWebsockets := some true,
    contextPromotionTarget := some "m2",
    priority := some 3,
    thinking := some sampleThinkingConfig,
    compat := some (Lean.Json.mkObj [("a", Lean.Json.bool true)])
  }

private def sampleModelMinimal : ModelInfo :=
  {
    id := "m2",
    name := "Model Two",
    api := "openai-completions",
    provider := "p1",
    baseUrl := "https://example.invalid",
    reasoning := false,
    input := ["text"],
    cost := { input := 0.0, output := 0.0, cacheRead := 0.0, cacheWrite := 0.0 },
    contextWindow := none,
    maxTokens := none,
    headers := none,
    premiumMultiplier := none,
    preferWebsockets := none,
    contextPromotionTarget := none,
    priority := none,
    thinking := none,
    compat := none
  }

private def sampleModelCycleResult : ModelCycleResult :=
  { model := sampleModelInfo, thinkingLevel := some (.effort .high), isScoped := true }

private def sampleModelPickerRole : ModelPickerRole :=
  { role := "default", label := "Default", auto := some false }

private def sampleModelPickerRow : ModelPickerRow :=
  {
    provider := "p1",
    id := "m1",
    name := "Model One",
    role := some "quick",
    roles := some [sampleModelPickerRole],
    thinking := some [.off, .auto, .effort .high],
    thinkingLevel := some (.effort .high),
    overContext := some false,
    current := some true
  }

private def sampleModelPickerResult : ModelPickerResult :=
  { rows := [sampleModelPickerRow], recent := 1, total := 2 }

private def sampleImageContent : ImageContent :=
  {
    data := "iVBORw0KGgo=",
    mimeType := "image/png",
    detail := some .auto,
    url := none,
    providerFile := some (Lean.Json.mkObj [("k", Lean.Json.str "v")])
  }

private def sampleAudioContent : AudioContent :=
  {
    data := "UklGRg==",
    mimeType := "audio/wav",
    format := some "wav",
    sampleRate := some 16000.0,
    durationSeconds := some 1.5,
    sourcePath := some "clip.wav"
  }

private def sampleTextContent : TextContent :=
  { text := "hello", textSignature := some "text-sig" }

private def sampleThinkingContent : ThinkingContent :=
  {
    thinking := "reasoning",
    thinkingSignature := some "thinking-sig",
    itemId := some "item-1",
    narration := some true
  }

private def sampleRedactedThinkingContent : RedactedThinkingContent :=
  { data := "cmVkYWN0ZWQ=" }

private def sampleToolCall : ToolCall :=
  {
    id := "call1",
    name := "bash",
    arguments := Lean.Json.mkObj [("command", Lean.Json.str "echo hi")],
    thoughtSignature := some "tool-sig",
    intent := some "run a command",
    rawBlock := some "raw-block",
    customWireName := some "Bash",
    providerMetadata := some (Lean.Json.mkObj [("meta", Lean.Json.str "v")])
  }

private def sampleFallbackContent : FallbackContent :=
  {
    «from» := Lean.Json.mkObj [("provider", Lean.Json.str "p1")],
    to := Lean.Json.mkObj [("provider", Lean.Json.str "p2")]
  }

private def sampleAnthropicServerToolContent : AnthropicServerToolContent :=
  { block := Lean.Json.mkObj [("name", Lean.Json.str "web_search")] }

private def sampleUsageCost : UsageCost :=
  { input := 0.25, output := 0.5, cacheRead := 0.125, cacheWrite := 0.0625, total := 0.9375 }

private def sampleUsage : Usage :=
  {
    input := 10,
    output := 20,
    cacheRead := 1,
    cacheWrite := 2,
    totalTokens := 33,
    contextTokens := some 64,
    premiumRequests := some 1.0,
    reasoningTokens := some 5,
    orchestration := some (Lean.Json.mkObj [("step", jInt 1)]),
    cttl := some (Lean.Json.mkObj [("ttl", jInt 2)]),
    server := some (Lean.Json.mkObj [("region", Lean.Json.str "eu")]),
    credits := some (Lean.Json.mkObj [("nano", jInt 100)]),
    aiu := some (Lean.Json.mkObj [("nano", jInt 200)]),
    aiuMissing := some false,
    tokensMissing := some false,
    cost := sampleUsageCost
  }

private def sampleAssistantMessage : AssistantMessage :=
  {
    content := [
      .text sampleTextContent,
      .thinking sampleThinkingContent,
      .redactedThinking sampleRedactedThinkingContent,
      .fallback sampleFallbackContent,
      .anthropicServerTool sampleAnthropicServerToolContent,
      .image sampleImageContent,
      .toolCall sampleToolCall
    ],
    api := "anthropic-messages",
    provider := "p1",
    model := "m1",
    responseId := some "resp1",
    upstreamProvider := some "upstream-p",
    upstreamModel := some "upstream-m",
    usage := sampleUsage,
    stopReason := .toolUse,
    errorMessage := some "none",
    errorStatus := some 200,
    errorId := some 42.0,
    providerPayload := some (Lean.Json.mkObj [("raw", Lean.Json.bool true)]),
    timestamp := 100.0,
    duration := some 1.25,
    ttft := some 0.5,
    completedAt := some 102.0
  }

private def sampleUserMessageText : UserMessage :=
  {
    content := .text "ping",
    parentIrc := none,
    synthetic := none,
    steering := none,
    liveSteered := none,
    historyRewriteAt := none,
    attribution := none,
    providerPayload := none,
    timestamp := 1.0
  }

private def sampleUserMessageBlocks : UserMessage :=
  {
    content := .blocks [.text sampleTextContent, .image sampleImageContent,
      .audio sampleAudioContent],
    parentIrc := some { «from» := "parent-1", body := "please continue" },
    synthetic := some false,
    steering := some true,
    liveSteered := some false,
    historyRewriteAt := some 55.5,
    attribution := some .user,
    providerPayload := some (Lean.Json.mkObj [("kind", Lean.Json.str "user")]),
    timestamp := 2.5
  }

private def sampleDeveloperMessage : DeveloperMessage :=
  {
    content := .text "system note",
    attribution := some .agent,
    synthetic := some false,
    userInitiated := some true,
    providerPayload := some (Lean.Json.mkObj [("kind", Lean.Json.str "dev")]),
    timestamp := 3.0
  }

private def sampleToolResultMessage : ToolResultMessage :=
  {
    toolCallId := "call1",
    toolName := "bash",
    content := [.text sampleTextContent, .image sampleImageContent,
      .audio sampleAudioContent],
    details := some (Lean.Json.mkObj [("exit", jInt 0)]),
    isError := false,
    attribution := some .user,
    prunedAt := some 4.5,
    useless := some false,
    noop := some false,
    timestamp := 5.0
  }

private def sampleBashExecutionMessage : BashExecutionMessage :=
  {
    command := "echo hi",
    output := "hi",
    exitCode := some 0,
    cancelled := false,
    truncated := false,
    images := some [sampleImageContent],
    «meta» := some (Lean.Json.mkObj [("dir", Lean.Json.str "work")]),
    timestamp := 6.0,
    excludeFromContext := some false
  }

private def samplePythonExecutionMessage : PythonExecutionMessage :=
  {
    code := "print('hi')",
    output := "hi",
    exitCode := some 0,
    cancelled := false,
    truncated := false,
    «meta» := some (Lean.Json.mkObj [("kernel", Lean.Json.str "py")]),
    timestamp := 7.0,
    excludeFromContext := some true
  }

private def sampleCustomMessage : CustomMessage :=
  {
    customType := "note",
    content := .text "custom",
    display := true,
    details := some (Lean.Json.mkObj [("source", Lean.Json.str "ui")]),
    attribution := some .agent,
    timestamp := 8.0,
    excludeFromContext := some true
  }

private def sampleHookMessage : HookMessage :=
  {
    customType := "hook",
    content := .blocks [.text sampleTextContent],
    display := false,
    details := some (Lean.Json.mkObj [("hook", Lean.Json.str "pre")]),
    attribution := none,
    timestamp := 9.0
  }

private def sampleBranchSummaryMessage : BranchSummaryMessage :=
  { summary := "branch summary", fromId := "entry-1", timestamp := 10.0 }

private def sampleCompactionSummaryMessage : CompactionSummaryMessage :=
  {
    summary := "compaction summary",
    shortSummary := some "short",
    tokensBefore := 100,
    tokensAfter := some 20,
    method := some "auto",
    providerPayload := some (Lean.Json.mkObj [("raw", jInt 1)]),
    timestamp := 11.0
  }

private def sampleFileMentionItem : FileMentionItem :=
  {
    path := "src/main.lean",
    content := "def main := 1",
    lineCount := some 1,
    byteSize := some 17,
    skippedReason := none,
    image := none
  }

private def sampleSkippedFileMentionItem : FileMentionItem :=
  {
    path := "blob.bin",
    content := "",
    lineCount := none,
    byteSize := none,
    skippedReason := some .binary,
    image := some sampleImageContent
  }

private def sampleFileMentionMessage : FileMentionMessage :=
  {
    files := [sampleFileMentionItem, sampleSkippedFileMentionItem],
    timestamp := 12.0
  }

private def sampleMessagesPage : MessagesPage :=
  {
    messages := [.user sampleUserMessageBlocks],
    totalMessages := 2,
    nextCursor := some "cursor-2"
  }

private def sampleTodoItem : TodoItem :=
  { content := "write check", status := .inProgress, details := some "all fields", notes := some ["one", "two"] }

private def sampleTodoPhase : TodoPhase :=
  { name := "phase", tasks := [sampleTodoItem] }

private def sampleContextUsage : ContextUsage :=
  { tokens := 10, contextWindow := 100, percent := 0.5 }

private def sampleQueuedMessagesState : QueuedMessagesState :=
  { steering := ["a"], followUp := ["b"], liveSteered := 2 }

private def sampleToolDescriptor : ToolDescriptor :=
  {
    name := "bash",
    description := "Run a shell command.",
    parameters := some (Lean.Json.mkObj [("type", Lean.Json.str "object")]),
    examples := some [Lean.Json.mkObj [("command", Lean.Json.str "true")]]
  }

private def sampleGoal : Goal :=
  {
    id := "goal1",
    objective := "ship",
    status := .budgetLimited,
    tokenBudget := some 500,
    tokensUsed := 100,
    timeUsedSeconds := 12.5,
    createdAt := 100,
    updatedAt := 200
  }

private def sampleGoalModeState : GoalModeState :=
  { enabled := true, mode := .active, reason := some .completed, goal := sampleGoal }

private def sampleGoalResult : GoalResult :=
  { goal := some sampleGoal, state := some sampleGoalModeState }

private def emptyGoalResult : GoalResult := { goal := none, state := none }

private def sampleQueuedRestored : RestoredQueuedMessage :=
  {
    text := "queued",
    richText := some (Lean.Json.mkObj [("kind", Lean.Json.str "rich")]),
    images := some [sampleImageContent],
    audios := some [sampleAudioContent]
  }

private def samplePublishedShellJob : PublishedShellJob :=
  {
    id := "job1",
    token := 7,
    label := "sleep",
    pid := some 1234,
    deadlineAt := some 200.0,
    observeOnly := true,
    streams := true
  }

private def sampleShellForkOutcome : ShellForkOutcome :=
  { carried := true, jobs := false }

private def sampleLineRange : LineRange := { first := 1, last := 5 }

private def sampleBashResult : BashResult :=
  {
    backgroundJobs := some [samplePublishedShellJob],
    output := "done",
    exitCode := some 0,
    cancelled := false,
    timedOut := some false,
    outputIncomplete := some false,
    truncated := false,
    totalLines := 1,
    totalBytes := 4,
    outputLines := 1,
    outputBytes := 4,
    artifactId := some "artifact1",
    artifactElidedBytes := some 0,
    elidedBytes := some 0,
    elidedLines := some 0,
    columnDroppedBytes := some 0,
    columnTruncatedLines := some 0,
    columnTruncatedRange := some sampleLineRange,
    columnMax := some 80,
    artifactError := some (Lean.Json.mkObj [("message", Lean.Json.str "none")]),
    minimized := some (Lean.Json.mkObj [("lines", jInt 1)]),
    workingDir := some "work",
    movedCwd := some false,
    errexit := some false,
    exited := some true,
    images := some [sampleImageContent],
    trace := some (Lean.Json.mkObj [("steps", jInt 2)]),
    fork := some sampleShellForkOutcome
  }

private def sampleSubagentSnapshot : SubagentSnapshot :=
  {
    id := "sub1",
    index := 0,
    agent := "worker",
    agentSource := .project,
    description := some "Subagent",
    status := .running,
    task := some "task",
    assignment := some "assignment",
    sessionFile := some "sub.jsonl",
    lastUpdate := 123,
    progress := some (Lean.Json.mkObj [("pct", jInt 50)]),
    parentToolCallId := some "call1"
  }

private def samplePromptError : PromptError :=
  {
    message := "limit reached",
    provider := some "example",
    model := some "m1",
    httpStatus := some 429,
    retryable := false,
    code := some .costCap
  }

private def sampleSessionState : SessionState :=
  {
    model := some sampleModelInfo,
    thinkingLevel := some (.effort .high),
    configuredThinkingLevel := some .auto,
    thinkingLevels := some [.off, .auto, .effort .low],
    isStreaming := true,
    isCompacting := false,
    steeringMode := .all,
    followUpMode := .all,
    interruptMode := .wait,
    continueShortcuts := some [".", "c"],
    sessionFile := some "session.jsonl",
    sessionId := "s1",
    sessionName := some "demo",
    autoCompactionEnabled := true,
    fastModeEnabled := true,
    fastModeActive := true,
    slowModeSupported := true,
    slowModeEnabled := true,
    slowModeScope := some .session,
    usageLimit := some (.lowPriority 100.5 (some 25)),
    tokensPerSecond := some 12.5,
    messageCount := 4,
    queuedMessageCount := 1,
    hasPendingAsyncWork := true,
    isSettled := true,
    queuedMessages := sampleQueuedMessagesState,
    todoPhases := [sampleTodoPhase],
    systemPrompt := ["sys"],
    dumpTools := [sampleToolDescriptor],
    contextUsage := some sampleContextUsage,
    goal := some sampleGoalModeState
  }

private def defaultSessionState : SessionState :=
  {
    model := none,
    thinkingLevel := none,
    configuredThinkingLevel := none,
    thinkingLevels := none,
    isStreaming := false,
    isCompacting := false,
    steeringMode := .oneAtATime,
    followUpMode := .oneAtATime,
    interruptMode := .immediate,
    continueShortcuts := none,
    sessionFile := none,
    sessionId := "s-default",
    sessionName := none,
    autoCompactionEnabled := false,
    fastModeEnabled := false,
    fastModeActive := false,
    slowModeSupported := false,
    slowModeEnabled := false,
    slowModeScope := none,
    usageLimit := none,
    tokensPerSecond := none,
    messageCount := 0,
    queuedMessageCount := 0,
    hasPendingAsyncWork := false,
    isSettled := false,
    queuedMessages := { steering := [], followUp := [], liveSteered := 0 },
    todoPhases := [],
    systemPrompt := [],
    dumpTools := [],
    contextUsage := none,
    goal := none
  }

private def sampleTokenUsage : TokenUsage :=
  { input := 100, output := 50, reasoning := 10, cacheRead := 5, cacheWrite := 6, total := 171 }

private def sampleSessionCredits : SessionCredits :=
  { cost := 1.0, committedCost := 0.5, acuCost := 0.25 }

private def sampleSessionAiu : SessionAiu :=
  { nano := 1000000000.0, unknownCalls := 0 }

private def sampleSessionStats : SessionStats :=
  {
    sessionFile := some "session.jsonl",
    sessionId := "s1",
    userMessages := 1,
    assistantMessages := 2,
    toolCalls := 3,
    toolResults := 4,
    totalMessages := 10,
    tokens := sampleTokenUsage,
    premiumRequests := 2.0,
    cost := 3.25,
    credits := some sampleSessionCredits,
    tokensMissingCalls := some 1,
    aiu := some sampleSessionAiu,
    routedModels := some [("m1", 2.0)],
    editRejections := some [("err", 1)],
    contextUsage := some sampleContextUsage
  }

private def sampleSlashSubcommand : SlashSubcommand :=
  { name := "all", description := some "All topics", usage := some "/help all" }

private def sampleSlashCommand : AvailableSlashCommand :=
  {
    name := "help",
    aliases := some ["?"],
    description := some "Show help",
    input := some { hint := some "topic" },
    subcommands := some [sampleSlashSubcommand],
    source := .mcpPrompt
  }

private def sampleHostTool : HostToolDefinition :=
  {
    name := "lookup",
    label := some "Lookup",
    description := "Look up a value",
    parameters := Lean.Json.mkObj [("type", Lean.Json.str "object")],
    hidden := some false,
    loadMode := some .discoverable,
    readsSkillUris := some true
  }

private def sampleHostUriScheme : HostUriSchemeDefinition :=
  { scheme := "host", description := some "Host files", writable := some true, immutable := some false }

private def readyV2 : Frame :=
  .ready (some 1) (some [1, 2]) (some 1048576) (some 67108864) (some true)

private def readyV1 : Frame :=
  .ready (some 1) none none none none

private def readyAbsent : Frame :=
  .ready none none none none none

private def responseFrame (id : String) (command : String) (data : ResponseData) : Frame :=
  .response (some id) command true data none none

private def sampleCensus : List Frame :=
  [
    readyV2,
    readyV1,
    readyAbsent,
    .response (some "e1") "negotiate_protocol" false .noData (some "bad") (some "code1"),
    .response (some "r0") "steer" true .noData none none,
    responseFrame "r1" "get_messages"
      (.getMessages [.user sampleUserMessageText, .assistant sampleAssistantMessage,
        .toolResult sampleToolResultMessage]),
    responseFrame "r2" "negotiate_protocol" (.negotiateProtocol 2),
    responseFrame "r3" "prompt" (.promptAck { agentInvoked := some false }),
    responseFrame "r4" "remove_queued_message"
      (.removeQueuedMessage
        { removed := true, images := some [sampleImageContent], imagesDropped := some true }),
    responseFrame "r5" "promote_queued_message" (.promoteQueuedMessage { promoted := true }),
    responseFrame "r6" "abort_and_deliver_queue" (.abortAndDeliverQueue true),
    responseFrame "r7" "abort_and_restore_queue"
      (.abortAndRestoreQueue
        { steering := [sampleQueuedRestored], followUp := [sampleQueuedRestored],
          imagesDropped := some true, truncated := some true }),
    responseFrame "r8" "new_session" (.cancellation { cancelled := true }),
    responseFrame "r9" "clear_context" (.clearContext 3.5),
    responseFrame "r10" "open_session"
      (.openSession
        { cancelled := false, resumed := true, sessionId := "s1",
          sessionFile := some "session.jsonl" }),
    responseFrame "r11" "get_state" (.sessionState sampleSessionState),
    responseFrame "r12" "get_state" (.sessionState defaultSessionState),
    responseFrame "r13" "set_fast_mode" (.fastMode { enabled := true, active := true }),
    responseFrame "r14" "set_slow_mode" (.enabled true),
    responseFrame "r15" "cycle_thinking_level"
      (.thinkingLevelCycle (some { level := .high })),
    responseFrame "r16" "cycle_thinking_level" (.thinkingLevelCycle none),
    responseFrame "r17" "get_available_thinking_levels"
      (.availableThinkingLevels [.off, .inherit, .effort .xhigh]),
    responseFrame "r18" "set_cache_warming" (.cacheWarmingMode .streaming),
    responseFrame "r19" "get_session_lease" (.sessionLease ["s1"] ["s2"]),
    responseFrame "r20" "goal" (.goal sampleGoalResult),
    responseFrame "r21" "goal" (.goal emptyGoalResult),
    responseFrame "r22" "set_todos" (.todos [sampleTodoPhase]),
    responseFrame "r23" "set_event_filter" (.eventFilter (some ["turn_end"]) (some .delta)),
    responseFrame "r24" "set_event_filter" (.eventFilter none none),
    responseFrame "r25" "set_host_tools" (.hostTools ["lookup"]),
    responseFrame "r26" "set_host_uri_schemes" (.uriSchemes ["host"]),
    responseFrame "r27" "set_subagent_subscription" (.subagentSubscription .events),
    responseFrame "r28" "set_model" (.model sampleModelInfo),
    responseFrame "r29" "set_model" (.model sampleModelMinimal),
    responseFrame "r30" "cycle_model" (.modelCycle (some sampleModelCycleResult)),
    responseFrame "r31" "cycle_model" (.modelCycle none),
    responseFrame "r32" "get_available_models" (.models [sampleModelInfo, sampleModelMinimal]),
    responseFrame "r33" "get_model_picker" (.modelPicker sampleModelPickerResult),
    responseFrame "r34" "get_available_commands" (.slashCommands [sampleSlashCommand]),
    responseFrame "r35" "get_session_stats" (.sessionStats sampleSessionStats),
    responseFrame "r36" "bash" (.bashResult sampleBashResult),
    responseFrame "r37" "get_subagents" (.subagents [sampleSubagentSnapshot]),
    responseFrame "r38" "get_messages_page" (.messagesPage sampleMessagesPage),
    responseFrame "r39" "get_messages_page"
      (.messagesPage { messages := [], totalMessages := 0, nextCursor := none }),
    .prompt_result (some "p1") true .completed none true,
    .prompt_result (some "p2") true .error (some samplePromptError) true,
    .prompt_result none true .aborted none true,
    .agent_start (some ["call1"]),
    .agent_start none,
    .agent_end
      [
        .user sampleUserMessageText,
        .developer sampleDeveloperMessage,
        .assistant sampleAssistantMessage,
        .toolResult sampleToolResultMessage,
        .bashExecution sampleBashExecutionMessage,
        .pythonExecution samplePythonExecutionMessage,
        .custom sampleCustomMessage,
        .hookMessage sampleHookMessage,
        .branchSummary sampleBranchSummaryMessage,
        .compactionSummary sampleCompactionSummaryMessage,
        .fileMention sampleFileMentionMessage
      ]
      (some 1) (some true) (some true) (some false)
      (some (Lean.Json.mkObj [("ms", jInt 5)]))
      (some (Lean.Json.mkObj [("covered", Lean.Json.bool true)])),
    .agent_end [] none none none none none none,
    .turn_start,
    .turn_end (.user sampleUserMessageText) [sampleToolResultMessage],
    .turn_end (.assistant sampleAssistantMessage) [],
    .message_start (.assistant sampleAssistantMessage) (some "msg-1"),
    .message_start (.assistant sampleAssistantMessage) none,
    .message_update (.assistant sampleAssistantMessage)
      (.start sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.textStart 0 sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.textDelta 0 "hel" sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.textEnd 0 "hello" sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.thinkingStart 1 sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.thinkingDelta 1 "rea" sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.thinkingEnd 1 "reason" sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.imageEnd 2 sampleImageContent sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.toolCallStart 3 sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.toolCallDelta 3 "{\"command\":" sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.toolCallEnd 3 sampleToolCall sampleAssistantMessage) (some "msg-1"),
    .message_update (.assistant sampleAssistantMessage)
      (.done .stop sampleAssistantMessage) none,
    .message_update (.assistant sampleAssistantMessage)
      (.error .aborted sampleAssistantMessage) (some "msg-1"),
    .message_end (.assistant sampleAssistantMessage) (some "msg-1"),
    .message_end (.user sampleUserMessageText) none,
    .session_settled,
    .negotiate_protocol (some "c1") { protocolVersion := 2 },
    .prompt (some "c2")
      { message := "hello", images := some [sampleImageContent], streamingBehavior := some .followUp },
    .steer (some "c3") { message := "steer", images := some [sampleImageContent] },
    .follow_up (some "c4") { message := "follow", images := none },
    .remove_queued_message (some "c5") { message := "queued", queue := .followUp },
    .promote_queued_message (some "c6") { message := "queued" },
    .abort (some "c7"),
    .abort none,
    .abort_and_prompt (some "c8") { message := "now", images := some [sampleImageContent] },
    .abort_and_restore_queue (some "c9"),
    .abort_and_deliver_queue (some "c10"),
    .resume (some "c11"),
    .bash (some "c12") { command := "echo hi", excludeFromContext := some true },
    .abort_bash (some "c13"),
    .get_state (some "c14"),
    .set_fast_mode (some "c15") { enabled := true },
    .set_slow_mode (some "c16") { enabled := true },
    .set_steering_mode (some "c17") { mode := .all },
    .set_follow_up_mode (some "c18") { mode := .oneAtATime },
    .set_interrupt_mode (some "c19") { mode := .wait },
    .set_auto_compaction (some "c20") { enabled := false },
    .set_cache_warming (some "c21") { mode := .idle },
    .set_auto_retry (some "c22") { enabled := true },
    .abort_retry (some "c23"),
    .set_thinking_level (some "c24") { level := .effort .medium },
    .cycle_thinking_level (some "c25"),
    .get_available_thinking_levels (some "c26"),
    .set_ask_dialog (some "c27") { enabled := true },
    .new_session (some "c28") { parentSession := some "parent.jsonl", sessionId := some "s2" },
    .open_session (some "c29")
      { sessionDir := some "sessions", sessionId := some "s1",
        provider := some "p1", modelId := some "m1" },
    .switch_session (some "c30")
      { sessionPath := some "S.jsonl", sessionId := some "s1",
        provider := some "p1", modelId := some "m1" },
    .clear_context (some "c31"),
    .set_session_name (some "c32") { name := "demo" },
    .get_session_lease (some "c33") { sessionIds := ["s1", "s2"] },
    .get_subagents (some "c34"),
    .steer_subagent (some "c35") { subagentId := "sub1", message := "keep going" },
    .cancel_subagent (some "c36") { subagentId := "sub1" },
    .goal (some "c37") { op := .create, objective := some "ship", tokenBudget := some 500 },
    .set_todos (some "c38") { phases := [sampleTodoPhase] },
    .set_label (some "c39") { entryId := "e1", label := some "reviewed" },
    .set_event_filter (some "c40") { events := some ["turn_end", "agent_end"] },
    .set_event_filter (some "c40b") { events := none },
    .set_host_tools (some "c41") { tools := [sampleHostTool] },
    .set_host_uri_schemes (some "c42") { schemes := [sampleHostUriScheme] },
    .set_subagent_subscription (some "c43") { level := .progress },
    .set_model (some "c44")
      { provider := "p1", modelId := "m1", thinkingLevel := some (.effort .high),
        role := some "default" },
    .cycle_model (some "c45"),
    .get_available_models (some "c46"),
    .get_model_picker (some "c47") { query := some "m", limit := some 25 },
    .get_available_commands (some "c48"),
    .get_session_stats (some "c49"),
    .get_messages (some "c50"),
    .get_messages none,
    .get_messages_page (some "c51") { cursor := some "cursor-1", limit := some 25 },
    .get_messages_page (some "c52") { cursor := none, limit := none },
    .rpc_chunk
      (Lean.Json.mkObj
        [("type", Lean.Json.str "rpc_chunk"), ("chunkId", Lean.Json.str "c1"),
         ("index", jInt 0), ("count", jInt 2), ("byteLength", jInt 2048),
         ("data", Lean.Json.str "e30=")]),
    .unknown_frame
      (Lean.Json.mkObj
        [("type", Lean.Json.str "future_frame"), ("note", Lean.Json.str "kept raw")])
  ]

private def nearMissFrames : List Frame :=
  [readyV2, readyV1, readyAbsent,
   responseFrame "n1" "negotiate_protocol" (.negotiateProtocol 2),
   .response (some "x1") "bogus_command" false .noData (some "Unknown command: bogus_command") none,
   .prompt_result (some "p1") true .completed none true,
   .prompt_result (some "p2") true .error (some samplePromptError) true,
   .prompt_result none true .aborted none true]

private def fixtureExpected : List (String × Frame) :=
  [
    ("ready.jsonl", readyV2),
    ("ready_v1.jsonl", readyV1),
    ("ready_absent.jsonl", readyAbsent),
    ("response_success.jsonl",
      .response (some "n1") "negotiate_protocol" true (.negotiateProtocol 2) none none),
    ("response_failure.jsonl",
      .response (some "x1") "bogus_command" false .noData
        (some "Unknown command: bogus_command") none),
    ("response_todo_wrap.jsonl",
      .response (some "t1") "set_todos" true
        (.todos [{ name := "phase",
                   tasks := [{ content := "write check", status := .inProgress,
                               details := none, notes := some ["one"] }] }])
        none none),
    ("prompt_result.jsonl", .prompt_result (some "p1") true .completed none true),
    ("prompt_error.jsonl", .prompt_result (some "p2") true .error (some samplePromptError) true),
    ("set_event_filter_request.jsonl",
      .set_event_filter (some "f2") { events := none }),
    ("goal_request.jsonl",
      .goal (some "g1") { op := .create, objective := some "ship codec", tokenBudget := some 500 })
  ]

private def run : IO UInt32 := do
  let mut failures := 0

  -- Scenario 1: round-trip census and near-miss control.
  let mut idx := 0
  for frame in sampleCensus do
    let line := encodeFrame frame
    let noNewline := !line.contains '\n'
    failures ← check failures s!"census[{idx}] encode-line-no-newline" noNewline
      s!"encoded line contains newline: {line}"
    match decodeFrame defaultMaxFrameBytes (String.toUTF8 line) with
    | .ok decoded =>
        failures ← check failures s!"census[{idx}] encode-decode" (decoded == frame)
          s!"decoded {reprStr decoded} != original {reprStr frame}"
        let line2 := encodeFrame decoded
        failures ← check failures s!"census[{idx}] decode-encode" (line2 == line)
          s!"re-encoded differs: {line2} != {line}"
    | .error err =>
        failures ← check failures s!"census[{idx}] encode-decode" false
          s!"decode refused: {reprStr err} for {line}"
    idx := idx + 1

  -- Pairwise distinct encodings across the census.
  let mut collision := false
  let mut collisionDetail := ""
  let lines := sampleCensus.map fun f => (f, encodeFrame f)
  let mut i := 0
  for (fa, la) in lines do
    let mut j := 0
    for (fb, lb) in lines do
      if i < j && la == lb && fa != fb then
        collision := true
        collisionDetail := s!"{la} encodes distinct frames"
      j := j + 1
    i := i + 1
  failures ← check failures "census pair-distinct encodings" (!collision) collisionDetail

  -- Near-miss spot check on the ready/response/prompt-result family.
  let nearEncoded := nearMissFrames.map fun f => (f, encodeFrame f)
  let mut nearOk := true
  let mut nearDetail := ""
  for (fa, la) in nearEncoded do
    match decodeFrame defaultMaxFrameBytes (String.toUTF8 la) with
    | .ok decoded =>
        for (fb, _) in nearEncoded do
          if fa != fb && decoded == fb then
            nearOk := false
            nearDetail := s!"frame {reprStr fa} decoded as distinct {reprStr fb}"
    | .error err =>
        nearOk := false
        nearDetail := s!"decode refused: {reprStr err}"
  let mut nearDistinct := true
  let mut k := 0
  for (_, la) in nearEncoded do
    let mut m := 0
    for (_, lb) in nearEncoded do
      if k < m && la == lb then nearDistinct := false
      m := m + 1
    k := k + 1
  failures ← check failures "near-miss ready/response/prompt-result" (nearOk && nearDistinct)
    nearDetail

  -- Fixture decode, encode, and exact wire-shape checks.
  for (name, expected) in fixtureExpected do
    let text ← readText name
    let bytes := String.toUTF8 text
    match decodeFrame defaultMaxFrameBytes bytes with
    | .ok decoded =>
        failures ← check failures s!"fixture {name} decodes" (decoded == expected)
          s!"decoded {reprStr decoded} != {reprStr expected}"
        let encoded := encodeFrame decoded
        match decodeFrame defaultMaxFrameBytes (String.toUTF8 encoded) with
        | .ok again =>
            failures ← check failures s!"fixture {name} re-decodes" (again == expected)
              s!"re-decoded {reprStr again} != {reprStr expected}"
        | .error err =>
            failures ← check failures s!"fixture {name} re-decodes" false
              s!"refused: {reprStr err}"
        let encodedJson := parseJson? encoded
        let fixtureJson := parseJson? text
        let shapeOk := match encodedJson, fixtureJson with
          | some a, some b => a == b
          | _, _ => false
        failures ← check failures s!"fixture {name} wire-shape" shapeOk
          s!"encoded {encoded} != fixture {text}"
    | .error err =>
        failures ← check failures s!"fixture {name} decodes" false
          s!"refused: {reprStr err}"

  -- Scenario 2: typed refusals with affirmative controls.
  let malformed ← readBytes "malformed.jsonl"
  match decodeFrame defaultMaxFrameBytes malformed with
  | .error (.malformedJson detail) =>
      failures ← check failures "refusal malformedJson" (detail != "") "empty detail"
  | .error other =>
      failures ← check failures "refusal malformedJson" false s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "refusal malformedJson" false s!"decoded {reprStr frame}"
  -- control: same detector accepts a valid fixture
  let readyText ← readText "ready.jsonl"
  let readyBytes := String.toUTF8 readyText
  match decodeFrame defaultMaxFrameBytes readyBytes with
  | .ok frame =>
      failures ← check failures "malformedJson control accepts valid" (frame == readyV2)
        s!"decoded {reprStr frame}"
  | .error err =>
      failures ← check failures "malformedJson control accepts valid" false
        s!"refused: {reprStr err}"

  let invalidUtf8 ← readBytes "invalid_utf8.jsonl"
  match decodeFrame defaultMaxFrameBytes invalidUtf8 with
  | .error .invalidUtf8 =>
      failures ← check failures "refusal invalidUtf8" true
  | .error other =>
      failures ← check failures "refusal invalidUtf8" false s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "refusal invalidUtf8" false s!"decoded {reprStr frame}"
  -- control: valid UTF-8 fixture accepted
  match decodeFrame defaultMaxFrameBytes readyBytes with
  | .ok _ => failures ← check failures "invalidUtf8 control accepts valid" true
  | .error err =>
      failures ← check failures "invalidUtf8 control accepts valid" false s!"refused: {reprStr err}"

  -- valid-shaped line over the advertised limit
  let validLimit := readyBytes.size - 1
  match decodeFrame validLimit readyBytes with
  | .error (.frameTooLarge size limit) =>
      let ok := size == readyBytes.size && limit == validLimit
      failures ← check failures "refusal frameTooLarge valid-shaped" ok
        s!"size={size} limit={limit} expected size={readyBytes.size} limit={validLimit}"
  | .error other =>
      failures ← check failures "refusal frameTooLarge valid-shaped" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "refusal frameTooLarge valid-shaped" false
        s!"decoded {reprStr frame}"
  -- control: same line under raised limit decodes fine
  match decodeFrame readyBytes.size readyBytes with
  | .ok frame =>
      failures ← check failures "frameTooLarge control raised limit decodes"
        (frame == readyV2) s!"decoded {reprStr frame}"
  | .error err =>
      failures ← check failures "frameTooLarge control raised limit decodes" false
        s!"refused: {reprStr err}"

  -- garbage line over the limit refuses as frameTooLarge, not malformedJson
  let garbage ← readBytes "garbage.jsonl"
  let garbageLimit := garbage.size - 1
  match decodeFrame garbageLimit garbage with
  | .error (.frameTooLarge size limit) =>
      let ok := size == garbage.size && limit == garbageLimit
      failures ← check failures "refusal frameTooLarge garbage" ok
        s!"size={size} limit={limit}"
  | .error other =>
      failures ← check failures "refusal frameTooLarge garbage" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "refusal frameTooLarge garbage" false
        s!"decoded {reprStr frame}"
  -- control: the same garbage line under a raised limit reaches JSON parse
  match decodeFrame garbage.size garbage with
  | .error (.malformedJson _) =>
      failures ← check failures "frameTooLarge garbage raised limit reaches parse" true
  | .error other =>
      failures ← check failures "frameTooLarge garbage raised limit reaches parse" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "frameTooLarge garbage raised limit reaches parse" false
        s!"decoded {reprStr frame}"

  -- default limit: a line of exactly the default limit is not too large,
  -- and a line over it refuses with the default limit recorded.
  failures ← check failures "default max frame bytes constant"
    (defaultMaxFrameBytes == 1048576) s!"got {defaultMaxFrameBytes}"
  let huge := ByteArray.mk (Array.replicate (2 * defaultMaxFrameBytes) (120 : UInt8))
  match decodeFrame defaultMaxFrameBytes huge with
  | .error (.frameTooLarge size limit) =>
      let ok := size == 2 * defaultMaxFrameBytes && limit == defaultMaxFrameBytes
      failures ← check failures "refusal frameTooLarge 2MiB garbage" ok
        s!"size={size} limit={limit}"
  | .error other =>
      failures ← check failures "refusal frameTooLarge 2MiB garbage" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "refusal frameTooLarge 2MiB garbage" false
        s!"decoded {reprStr frame}"
  match decodeFrame huge.size huge with
  | .error (.malformedJson _) =>
      failures ← check failures "2MiB garbage raised limit reaches parse" true
  | .error other =>
      failures ← check failures "2MiB garbage raised limit reaches parse" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "2MiB garbage raised limit reaches parse" false
        s!"decoded {reprStr frame}"

  -- Scenario 3: badFrameShape.
  let badResponse ← readBytes "bad_response_missing_success.jsonl"
  match decodeFrame defaultMaxFrameBytes badResponse with
  | .error (.badFrameShape detail) =>
      failures ← check failures "badFrameShape known type wrong fields" (detail != "")
        "empty detail"
  | .error other =>
      failures ← check failures "badFrameShape known type wrong fields" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "badFrameShape known type wrong fields" false
        s!"decoded {reprStr frame}"

  let missingType ← readBytes "missing_type.jsonl"
  match decodeFrame defaultMaxFrameBytes missingType with
  | .error (.badFrameShape detail) =>
      failures ← check failures "badFrameShape missing type" (detail != "") "empty detail"
  | .error other =>
      failures ← check failures "badFrameShape missing type" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "badFrameShape missing type" false
        s!"decoded {reprStr frame}"

  -- set_event_filter's messageUpdates is response-side only; a request carrying it is refused.
  let rejectedEventFilter ← readBytes "set_event_filter_rejected.jsonl"
  match decodeFrame defaultMaxFrameBytes rejectedEventFilter with
  | .error (.badFrameShape detail) =>
      failures ← check failures "badFrameShape event filter request messageUpdates"
        (detail != "") "empty detail"
  | .error other =>
      failures ← check failures "badFrameShape event filter request messageUpdates" false
        s!"wrong error {reprStr other}"
  | .ok frame =>
      failures ← check failures "badFrameShape event filter request messageUpdates" false
        s!"decoded {reprStr frame}"
  -- control: the same detector accepts a valid set_event_filter request fixture
  let validEventFilter ← readText "set_event_filter_request.jsonl"
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 validEventFilter) with
  | .ok _ => failures ← check failures "badFrameShape control accepts valid request" true
  | .error err =>
      failures ← check failures "badFrameShape control accepts valid request" false
        s!"refused: {reprStr err}"

  -- Scenario 4: additivity envelopes.
  let unknownText ← readText "unknown_frame.jsonl"
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 unknownText) with
  | .ok (.unknown_frame raw) =>
      let fixtureJson := parseJson? unknownText
      let same := match fixtureJson with
        | some j => raw == j
        | none => false
      failures ← check failures "unknown type carries raw JSON" same
        s!"raw {reprStr raw} != fixture {unknownText}"
      let encoded := encodeFrame (.unknown_frame raw)
      let shapeOk := match parseJson? encoded with
        | some j => raw == j
        | none => false
      failures ← check failures "unknown envelope encodes raw JSON" shapeOk
        s!"encoded {encoded}"
  | .ok other =>
      failures ← check failures "unknown type carries raw JSON" false
        s!"decoded as {reprStr other}"
  | .error err =>
      failures ← check failures "unknown type carries raw JSON" false
        s!"refused: {reprStr err}"

  let chunkText ← readText "rpc_chunk.jsonl"
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 chunkText) with
  | .ok (.rpc_chunk raw) =>
      let fixtureJson := parseJson? chunkText
      let same := match fixtureJson with
        | some j => raw == j
        | none => false
      failures ← check failures "rpc_chunk decodes to its envelope" same
        s!"raw {reprStr raw} != fixture {chunkText}"
      let encoded := encodeFrame (.rpc_chunk raw)
      let shapeOk := match parseJson? encoded with
        | some j => raw == j
        | none => false
      failures ← check failures "rpc_chunk envelope encodes raw JSON" shapeOk
        s!"encoded {encoded}"
  | .ok other =>
      failures ← check failures "rpc_chunk decodes to its envelope" false
        s!"decoded as {reprStr other}"
  | .error err =>
      failures ← check failures "rpc_chunk decodes to its envelope" false
        s!"refused: {reprStr err}"

  -- Scenario 5: ready-frame parsing, including absent optional fields.
  let readyAbsentText ← readText "ready_absent.jsonl"
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 readyAbsentText) with
  | .ok (.ready pv spv mfb mrb sbe) =>
      let allNone := pv == none && spv == none && mfb == none && mrb == none && sbe == none
      failures ← check failures "ready absent fields decode to none" allNone
        s!"got pv={reprStr pv} spv={reprStr spv} mfb={reprStr mfb} mrb={reprStr mrb} sbe={reprStr sbe}"
  | .ok other =>
      failures ← check failures "ready absent fields decode to none" false
        s!"decoded as {reprStr other}"
  | .error err =>
      failures ← check failures "ready absent fields decode to none" false
        s!"refused: {reprStr err}"

  let readyV1Text ← readText "ready_v1.jsonl"
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 readyV1Text) with
  | .ok frame =>
      failures ← check failures "ready v1 absent maxFrameBytes preserved none"
        (frame == readyV1) s!"decoded {reprStr frame}"
  | .error err =>
      failures ← check failures "ready v1 absent maxFrameBytes preserved none" false
        s!"refused: {reprStr err}"

  match decodeFrame defaultMaxFrameBytes readyBytes with
  | .ok (.ready pv spv mfb mrb sbe) =>
      let ok := pv == some 1 && spv == some [1, 2] && mfb == some 1048576 &&
        mrb == some 67108864 && sbe == some true
      failures ← check failures "ready live frame parses all fields" ok
        s!"got pv={reprStr pv} spv={reprStr spv} mfb={reprStr mfb} mrb={reprStr mrb} sbe={reprStr sbe}"
  | .ok other =>
      failures ← check failures "ready live frame parses all fields" false
        s!"decoded as {reprStr other}"
  | .error err =>
      failures ← check failures "ready live frame parses all fields" false
        s!"refused: {reprStr err}"

  if failures == 0 then
    IO.println "wire checks: all passed"
    pure 0
  else
    IO.println s!"wire checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
